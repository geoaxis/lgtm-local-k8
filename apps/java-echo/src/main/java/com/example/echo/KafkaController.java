package com.example.echo;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RestController;

@RestController
public class KafkaController {

    private static final Logger log = LoggerFactory.getLogger(KafkaController.class);
    static final String TOPIC = "demo";

    private final KafkaTemplate<String, String> kafka;

    public KafkaController(KafkaTemplate<String, String> kafka) {
        this.kafka = kafka;
    }

    @PostMapping("/produce")
    public String produce(@RequestBody String body) {
        log.info("HTTP /produce -> kafka topic={} body={}", TOPIC, body);
        kafka.send(TOPIC, body);
        return "queued";
    }

    @KafkaListener(topics = TOPIC, groupId = "java-echo")
    public void consume(String value) {
        log.info("kafka consumed topic={} value={}", TOPIC, value);
    }
}
