// The toy `greeter.Greeter` service shared by `tests/rpc_grpc.rs` and
// `examples/greeter_fixture.rs` (`include!`d by both).

pub mod greeter {
    include!(concat!(env!("OUT_DIR"), "/greeter.rs"));
}

const DESCRIPTOR: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/greeter_descriptor.bin"));

#[derive(Default)]
struct GreeterSvc;

#[tonic::async_trait]
impl greeter::greeter_server::Greeter for GreeterSvc {
    async fn say_hello(
        &self,
        request: tonic::Request<greeter::HelloRequest>,
    ) -> Result<tonic::Response<greeter::HelloReply>, tonic::Status> {
        let token = request
            .metadata()
            .get("x-token")
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);
        let name = request.into_inner().name;
        if name == "slow" {
            tokio::time::sleep(std::time::Duration::from_secs(3)).await;
        }
        if name == "boom" {
            return Err(tonic::Status::invalid_argument("name must not be 'boom'"));
        }
        let message = match token {
            Some(token) => format!("Hello, {name}! [token={token}]"),
            None => format!("Hello, {name}!"),
        };
        let mut response = tonic::Response::new(greeter::HelloReply {
            message,
            length: name.len() as i32,
        });
        response
            .metadata_mut()
            .insert("x-served-by", "greeter".parse().unwrap());
        Ok(response)
    }

    type CountdownStream = std::pin::Pin<
        Box<dyn tokio_stream::Stream<Item = Result<greeter::HelloReply, tonic::Status>> + Send>,
    >;

    async fn countdown(
        &self,
        request: tonic::Request<greeter::HelloRequest>,
    ) -> Result<tonic::Response<Self::CountdownStream>, tonic::Status> {
        let name = request.into_inner().name;
        let items: Vec<_> = (1..=3)
            .map(|i| {
                Ok(greeter::HelloReply {
                    message: format!("{name} #{i}"),
                    length: i,
                })
            })
            .collect();
        Ok(tonic::Response::new(Box::pin(tokio_stream::iter(items))))
    }

    async fn collect(
        &self,
        request: tonic::Request<tonic::Streaming<greeter::HelloRequest>>,
    ) -> Result<tonic::Response<greeter::HelloReply>, tonic::Status> {
        let mut stream = request.into_inner();
        let mut names = Vec::new();
        while let Some(msg) = stream.message().await? {
            names.push(msg.name);
        }
        Ok(tonic::Response::new(greeter::HelloReply {
            message: names.join("+"),
            length: names.len() as i32,
        }))
    }

    type ChatStream = std::pin::Pin<
        Box<dyn tokio_stream::Stream<Item = Result<greeter::HelloReply, tonic::Status>> + Send>,
    >;

    async fn chat(
        &self,
        request: tonic::Request<tonic::Streaming<greeter::HelloRequest>>,
    ) -> Result<tonic::Response<Self::ChatStream>, tonic::Status> {
        use tokio_stream::StreamExt;
        let replies = request.into_inner().map(|msg| {
            msg.map(|m| greeter::HelloReply {
                message: format!("echo {}", m.name),
                length: 0,
            })
        });
        Ok(tonic::Response::new(Box::pin(replies)))
    }
}
