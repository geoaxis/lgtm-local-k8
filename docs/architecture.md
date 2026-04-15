# Architecture

Local LGTM observability stack on Docker Desktop Kubernetes, with a Spring Boot demo app emitting traces, metrics, and logs through an OpenTelemetry Collector into Loki/Grafana/Tempo/Prometheus.

## Cluster topology

```mermaid
flowchart LR
  subgraph apps["ns: apps"]
    JE["java-echo<br/>(Spring Boot 4 / JDK 25)<br/>HTTP 8080 · gRPC 9090<br/>+ OTel Java agent 2.26.1"]
  end

  subgraph kafka["ns: kafka"]
    KO["Strimzi operator"]
    KB["kafka-combined-0<br/>(KRaft, Kafka 4.2.0)<br/>9092 plain · 9404 JMX/prom"]
    KO -. manages .-> KB
  end

  subgraph obs["ns: observability"]
    OC["otel-collector<br/>OTLP 4317/4318<br/>self 8888 · exported 8889"]
    PR["Prometheus"]
    TM["Tempo<br/>OTLP 4317 · HTTP 3200"]
    LK["Loki<br/>3100"]
    GF["Grafana :3000"]
  end

  JE -- "OTLP/HTTP :4318<br/>(traces, metrics, logs)" --> OC
  JE -- "produce/consume" --> KB

  OC -- "OTLP gRPC :4317" --> TM
  OC -- "OTLP HTTP /otlp" --> LK
  OC -- "scrape :9404 (k8s SD,<br/>label strimzi.io/cluster=kafka)" --> KB

  PR -- "scrape :8888 self" --> OC
  PR -- "scrape :8889 pipeline-exported<br/>(incl. servicegraph + spanmetrics)" --> OC
  PR -- "scrape :8080/actuator/prometheus<br/>(via pod annotations)" --> JE

  GF --> PR
  GF --> TM
  GF --> LK
```

Flux helm-controller reconciles every box in `observability` and `kafka` namespaces from `infrastructure/**/HelmRelease`. The Strimzi `Kafka` + `KafkaNodePool` CRs in `infrastructure/kafka/cluster.yaml` are applied by `tools/bootstrap.sh` *after* the operator's CRDs become Established.

## Telemetry signal flow

```mermaid
flowchart TB
  app["java-echo<br/>OTel SDK + javaagent"]

  subgraph collector["OTel Collector pipelines"]
    direction TB
    rcv_otlp["receivers: otlp"]
    rcv_prom["receivers: prometheus<br/>(self + kafka-strimzi)"]
    proc["processors:<br/>memory_limiter → resource → batch"]
    sg(("connector:<br/>servicegraph"))
    sm(("connector:<br/>spanmetrics"))
    exp_tempo["exporter: otlp/tempo"]
    exp_loki["exporter: otlphttp/loki"]
    exp_prom["exporter: prometheus :8889"]

    rcv_otlp --> proc
    proc -- traces --> exp_tempo
    proc -- traces --> sg
    proc -- traces --> sm
    sg -- traces_service_graph_* --> exp_prom
    sm -- traces_spanmetrics_* --> exp_prom
    rcv_prom --> proc
    proc -- metrics --> exp_prom
    proc -- logs --> exp_loki
  end

  app -- traces --> rcv_otlp
  app -- metrics --> rcv_otlp
  app -- "logs (logback OTel appender,<br/>MDC trace_id/span_id)" --> rcv_otlp

  exp_tempo --> Tempo
  exp_loki --> Loki
  exp_prom --> Prometheus
```

Key implementation points:

- **Logs carry trace context.** `OTEL_INSTRUMENTATION_LOGBACK_MDC_ENABLED=true` puts `trace_id`/`span_id` into MDC; the logback layout renders them and the OTel logback appender ships log records via OTLP.
- **Service-graph + RED metrics are derived from spans.** The `servicegraph` and `spanmetrics` connectors live *inside* the collector. Their output joins the metrics pipeline and is exposed on `:8889`. Prometheus must scrape `:8889` (job `otel-collector-exported`) for Grafana's Service Graph tab to populate.
- **Kafka JMX is scraped through the collector**, not directly by Prometheus. Strimzi exposes JMX-prom on broker pod port `tcp-prometheus` (9404); the collector's `prometheus` receiver discovers brokers via `kubernetes_sd_configs` filtered by label `strimzi.io/cluster=kafka`.

## Trace propagation across a request

```mermaid
sequenceDiagram
  autonumber
  participant C as Client (curl / grpcurl)
  participant A as java-echo<br/>(server span)
  participant K as Kafka broker
  participant Cn as java-echo<br/>(consumer span)
  participant OC as OTel Collector
  participant T as Tempo
  participant L as Loki

  C->>A: HTTP/gRPC request<br/>(no traceparent)
  Note over A: agent creates root span<br/>trace=T1, span=S1
  A->>K: produce(record)<br/>injects traceparent header
  Note over A: producer span S2 (parent S1)
  A-->>C: response (S1 ends)
  K-->>Cn: deliver record<br/>(traceparent in header)
  Note over Cn: consumer span S3<br/>parent = S2 (via header)
  Cn->>Cn: handler logic<br/>logs include trace_id=T1

  par async export
    A->>OC: OTLP spans S1,S2 + log records
    Cn->>OC: OTLP span S3 + log records
  end
  OC->>T: spans (full trace T1)
  OC->>L: log records (with trace_id=T1)
```

In Grafana:
- **Tempo → Search** finds trace `T1`. Click a span → "Logs for this span" jumps to Loki filtered by `service_name` + `trace_id` (configured via `tracesToLogsV2`).
- **Loki → Explore** on a log line: the `trace_id=...` derived field links back to Tempo.
- **Tempo → Service Graph** tab queries Prometheus for `traces_service_graph_request_*{client="java-echo", server="kafka"}` to render edges.

## Future: tracing streaming calls

The OTel Java agent treats each gRPC/HTTP-streaming RPC as a **single span** covering the lifetime of the stream, not one span per message. For useful streaming traces:

1. **Per-message child spans (manual).** Inject `@WithSpan` or use `Tracer` to open a child span on each `onNext`/each emitted Flux/Reactor element. Name them `stream.send` / `stream.recv`. Keep cardinality under control — high-rate streams produce a lot of spans.

2. **Span events instead of child spans.** For high-throughput streams, add `Span.current().addEvent("message", attrs)` per message instead of full child spans. Cheaper, still searchable in Tempo by event name.

3. **Propagate context across stream boundaries.** Server-streaming gRPC: the client → server `traceparent` is captured by the agent, but if your handler fans out to Kafka or another stream, propagate explicitly with `W3CTraceContextPropagator` so downstream spans hang off the right parent.

4. **Backpressure / long-lived streams.** A 30-minute stream = a 30-minute span. Tempo's default `max_duration` for ingest may drop it. Either close+reopen the parent span periodically (e.g. one parent per N messages or per minute) or raise Tempo's limits.

5. **Reactor / Project Reactor.** Use `io.opentelemetry.context.Context` with `Context.taskWrapping(...)` or the Reactor OTel integration so context follows the operator chain across schedulers.

6. **Kafka-stream-as-input.** Each consumed record already gets a span from the agent; for stream-processing topologies (Kafka Streams, Flink) link records together with span links rather than parent/child to model fan-in correctly.

For Grafana visibility on streams, the Service Graph tab will show edges as long as request counts > 0 over the time range. RED metrics from `spanmetrics` give per-operation throughput/latency — useful for spotting a slow stream consumer without opening individual traces.

## File map

| Concern | File |
|---|---|
| Cluster bootstrap | `tools/bootstrap.sh` |
| Strimzi operator HR | `infrastructure/kafka/kafka.yaml` |
| Kafka cluster CRs | `infrastructure/kafka/cluster.yaml` (applied post-CRDs) |
| OTel collector pipelines | `infrastructure/lgtm/otel-collector.yaml` |
| Prometheus scrape config | `infrastructure/lgtm/prometheus.yaml` |
| Grafana datasources / dashboards | `infrastructure/lgtm/grafana.yaml` |
| App deployment + agent injection | `apps/java-echo/helm/java-echo/templates/deployment.yaml` |
| App env / OTLP wiring | `apps/java-echo/helm/java-echo/values.yaml` |
