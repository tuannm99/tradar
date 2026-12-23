//! A real gRPC server (reflection on) for the Neovim specs: the toy
//! `greeter.Greeter` of `tests/fixtures/greeter.proto`. Prints `PORT <n>` on
//! stdout once it accepts connections, then serves until killed.
//! `nvim/tests/grpc_real_spec.lua` drives the plugin against it.
#![allow(clippy::result_large_err)]

use tonic::transport::Server as TonicServer;

include!("../tests/fixtures/greeter_svc.rs");

#[tokio::main]
async fn main() {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let incoming = tokio_stream::wrappers::TcpListenerStream::new(listener);
    let reflection = tonic_reflection::server::Builder::configure()
        .register_encoded_file_descriptor_set(DESCRIPTOR)
        .build_v1()
        .unwrap();
    println!("PORT {port}");
    TonicServer::builder()
        .add_service(greeter::greeter_server::GreeterServer::new(GreeterSvc))
        .add_service(reflection)
        .serve_with_incoming(incoming)
        .await
        .unwrap();
}
