# Async::HTTP

An asynchronous client and server implementation of HTTP/1.0, HTTP/1.1 and HTTP/2 including TLS. Support for streaming requests and responses. Built on top of [async](https://github.com/socketry/async), [io-endpoint](https://github.com/socketry/io-endpoint) and [io-stream](https://github.com/socketry/io-stream). [falcon](https://github.com/socketry/falcon) provides a rack-compatible server.

[![Development Status](https://github.com/socketry/async-http/workflows/Test/badge.svg)](https://github.com/socketry/async-http/actions?workflow=Test)

## Usage

Please see the [project documentation](https://socketry.github.io/async-http/) for more details.

  - [Getting Started](https://socketry.github.io/async-http/guides/getting-started/index) - This guide explains how to make HTTP requests and serve HTTP responses with `Async::HTTP`.

  - [Choosing a Client](https://socketry.github.io/async-http/guides/choosing-a-client/index) - This guide explains how to choose between ruby:`Async::HTTP::Internet`, ruby:`Async::HTTP::Client`, and higher-level interfaces for libraries.

  - [Concurrent Requests and Connection Pooling](https://socketry.github.io/async-http/guides/concurrent-requests/index) - This guide explains how to run HTTP requests concurrently while keeping request fan-out, connection usage, and resource life cycles bounded.

  - [Testing](https://socketry.github.io/async-http/guides/testing/index) - This guide explains how to test `Async::HTTP` clients and servers without depending on external HTTP services.

## Releases

Please see the [project releases](https://socketry.github.io/async-http/releases/index) for all releases.

### v0.107.0

  - Convert HTTP/2 trailer field names to lowercase when sending them, as is already done for headers (RFC 9113 §8.2.1). Previously, a trailer with a mixed-case name, e.g. `ETag` forwarded from an HTTP/1 peer, was sent as given, and the HTTP/2 peer rejected it.
  - Fail the pending response or body with the error when an HTTP/2 header block or trailer is rejected. Previously a rejected response raised a retryable `EOFError`, so the request could be sent again, and a body followed by rejected trailers ended as if it were complete.

### v0.106.0

  - `Async::HTTP::Protocol::HTTPS` now negotiates using the handlers it was constructed with (or registered via `#add`), instead of always using `Async::HTTP::Protocol::HTTPS::HANDLERS`, and merges the per-protocol options given to `#initialize` and `#add` with those given to `#client` and `#server`. Peers which don't negotiate a protocol with ALPN still use `HANDLERS[nil]` (HTTP/1.1) when the handlers have no `nil` entry. **Breaking change:** `HANDLERS` is now frozen; use `HTTPS.new(handlers)` or `#add` to customise the handlers. `#add` copies frozen handlers (including `HANDLERS`, and so `HTTPS.default`) rather than modifying them, and custom handlers no longer fall back to `HANDLERS` for other negotiated protocols.
  - `Async::HTTP::Protocol::HTTP1::Server#next_request` no longer waits for the previous request/response cycle to complete. `#each` only reads the next request once the request body has been consumed or closed, at which point the connection is idle or closed, so the wait was never used (and only worked for the first request). Calling `#next_request` before the cycle is complete raises `Protocol::HTTP1::ProtocolError`.
  - Fix `Async::HTTP::Proxy.endpoint`, which always failed with `NoMethodError`.
  - Require `protocol-http2` v0.29, which decodes and discards `HEADERS` received for a locally-initiated stream which was already reset, rather than failing the connection. This keeps HTTP/2 client connections usable when a server keeps sending on a stream which the client reset, e.g. after a malformed response.
  - **Breaking change:** Remove the remaining HTTP/2 server push code: `Async::HTTP::Protocol::HTTP2::Response#build_request` and `Async::HTTP::Protocol::HTTP2::Connection#promises` (which always returned `nil`). Server push support was removed in v0.54.0; the client disables push and rejects `PUSH_PROMISE` frames. As this removes public API, the next release should be a minor version bump.
  - Treat an HTTP/2 interim (1xx) response which ends the stream as malformed, as it must be followed by a final response (RFC 9113 §8.1): the stream is reset with `PROTOCOL_ERROR` and the request fails with `Protocol::HTTP2::StreamError`, rather than a retryable `EOFError`.
  - Treat an HTTP/2 `HEADERS` frame without `END_STREAM` received after the initial request or final response headers as malformed (RFC 9113 §8.1.1): the header block is decoded (to keep the HPACK state synchronized) and discarded, the stream is reset with `PROTOCOL_ERROR`, and reading the request or response body fails with `Protocol::HTTP2::StreamError`. Previously, such a frame replaced the headers (and, on the client, the status) of the request or response which had already been handed to the application, and then failed with `ArgumentError`, closing the connection without `GOAWAY`.
  - Treat a `101 Switching Protocols` response received over HTTP/2 as malformed, as HTTP/2 does not support it (RFC 9113 §8.6): the stream is reset with `PROTOCOL_ERROR` and the request fails with `Protocol::HTTP2::StreamError`. Previously it was handled as an interim response, which a proxy could forward to an HTTP/1 client, desynchronizing that connection.
  - Interim (1xx) responses without headers, e.g. `request.send_interim_response(100, nil)`, can now be sent over HTTP/1 and HTTP/2. Previously the server failed with `NoMethodError`, and over HTTP/2 the stream was reset, failing the request. This also affects interim responses received from an HTTP/2 upstream without headers and forwarded by a proxy.
  - Treat HTTP/2 responses which do not start with a valid `:status` pseudo-header (exactly three digits, `100` to `599`) as malformed: the stream is reset with `PROTOCOL_ERROR` and the request fails with `Protocol::HTTP2::StreamError`, without affecting other streams on the connection. Treat `PUSH_PROMISE` frames as connection errors (`Protocol::HTTP2::ProtocolError`, sending `GOAWAY` with `PROTOCOL_ERROR`). Previously these failed with `NameError`, `NoMethodError` or `ArgumentError`, tearing down the connection without sending `GOAWAY`, and status values such as `"0x64"` or `"2_00"` were accepted.
  - Require `protocol-http1` v0.43, which accepts interim responses without headers, and doesn't send interim responses to HTTP/1.0 clients (RFC 9110 Section 15.2).
  - Ignore the `upgrade` header in HTTP/1.0 requests, so `request.protocol` is `nil` and the application responds normally instead of with `101 Switching Protocols` (RFC 9110 Sections 7.8 and 15.2). Since protocol-http1 v0.42, such requests have no upgrade body, so accepting the upgrade left the connection half-upgraded: a proxy received no data from the client after the `101`.
  - Require `protocol-http1` v0.42, which rejects ambiguous HTTP/1 framing (a request whose transfer coding is not exactly `chunked`, or `transfer-encoding` in HTTP/1.0), strips trailing whitespace from header and trailer values, limits line length, head size and field count, and responds `400 Bad Request` to an overlong line.
  - Require `io-stream` v0.15, which never returns more than `limit` bytes from `gets`, and raises TLS errors when reading rather than treating them as the end of the stream.

### v0.105.0

  - Respond with `400 Bad Request` for any `Protocol::HTTP::BadRequest` raised while parsing HTTP/1 or HTTP/2 requests, include the exception class name without reflecting request data, and avoid reporting them as unhandled server errors.

### v0.103.0

  - Handle `RST_STREAM(NO_ERROR)` as an orderly HTTP/2 stream closure while still failing requests whose streams close before any response headers are received.

### v0.102.0

  - Requests assigned to an HTTP/2 connection which has already closed are refused before being written, allowing them to be retried safely.
  - HTTP/2 connections which received a graceful `GOAWAY` are removed from availability immediately, but remain in the pool until the server has finished answering the streams it accepted. The connection is closed after its final user releases it, so those requests no longer fail with `EOFError: Connection closed with N active stream(s)!`.

### v0.101.0

  - Handle remote disconnects in `Async::HTTP::Protocol::HTTP1::Server#each` without reporting them as server failures.

### v0.100.0

  - Added transport-neutral TLS configuration support to `Async::HTTP::Endpoint`.

### v0.99.0

  - Retry safe requests when a remote HTTP/2 endpoint resets the stream with `INTERNAL_ERROR` before returning a response.

### v0.98.1

  - Probe idle HTTP/1 connections before reuse, avoiding requests on connections already closed by the peer.

### v0.98.0

  - Rewind request bodies before retrying requests.

## See Also

  - [benchmark-http](https://github.com/socketry/benchmark-http) — A benchmarking tool to report on web server concurrency.
  - [falcon](https://github.com/socketry/falcon) — A rack compatible server built on top of `async-http`.
  - [async-websocket](https://github.com/socketry/async-websocket) — Asynchronous client and server websockets.
  - [async-rest](https://github.com/socketry/async-rest) — A RESTful resource layer built on top of `async-http`.
  - [async-http-faraday](https://github.com/socketry/async-http-faraday) — A faraday adapter to use `async-http`.

## Contributing

We welcome contributions to this project.

1.  Fork the repository.
2.  Create your feature branch (`git checkout -b my-new-feature`).
3.  Commit your changes (`git commit -am 'Add some feature.'`).
4.  Push to the branch (`git push origin my-new-feature`).
5.  Create a new pull request.

### Running Tests

To run the test suite:

``` bash
$ bundle exec sus
```

### Making Releases

To make a new release:

``` bash
$ bundle exec bake gem:release:patch # or minor or major
```

### Developer Certificate of Origin

In order to protect users of this project, we require all contributors to comply with the [Developer Certificate of Origin](https://developercertificate.org/). This ensures that all contributions are properly licensed and attributed.

### Community Guidelines

This project is best served by a collaborative and respectful environment. Treat each other professionally, respect differing viewpoints, and engage constructively. Harassment, discrimination, or harmful behavior is not tolerated. Communicate clearly, listen actively, and support one another. If any issues arise, please inform the project maintainers.
