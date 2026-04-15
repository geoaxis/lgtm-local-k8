package com.example.echo;

import com.example.echo.proto.EchoRequest;
import com.example.echo.proto.EchoResponse;
import com.example.echo.proto.EchoServiceGrpc;
import io.grpc.stub.StreamObserver;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.grpc.server.service.GrpcService;

@GrpcService
public class EchoServiceImpl extends EchoServiceGrpc.EchoServiceImplBase {

    private static final Logger log = LoggerFactory.getLogger(EchoServiceImpl.class);

    @Override
    public void echo(EchoRequest request, StreamObserver<EchoResponse> responseObserver) {
        log.info("gRPC echo received: {}", request.getMessage());
        responseObserver.onNext(EchoResponse.newBuilder().setMessage(request.getMessage()).build());
        responseObserver.onCompleted();
    }
}
