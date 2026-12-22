# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http2"
require "sus/fixtures/async/http"

describe Async::HTTP::Protocol::HTTP2 do
	include Sus::Fixtures::Async::HTTP::ServerContext
	
	let(:protocol) {subject}
	
	# Fields which an HTTP/1 request or response might carry, e.g. when proxied:
	let(:connection_specific_fields) do
		[
			["connection", "keep-alive"],
			["keep-alive", "timeout=5"],
			["proxy-connection", "keep-alive"],
			["transfer-encoding", "chunked"],
			["upgrade", "websocket"],
			["te", "gzip"],
			["x-end-to-end", "value"],
		]
	end
	
	with "a request with connection-specific fields" do
		let(:app) do
			Protocol::HTTP::Middleware.for do |request|
				# The test tracing backend adds e.g. `traceparent`, so only report the fields this test sends:
				sent = ["connection", "keep-alive", "proxy-connection", "transfer-encoding", "upgrade", "te", "x-end-to-end"]
				names = request.headers.fields.map{|name, value| name} & sent
				
				Protocol::HTTP::Response[200, {}, [names.sort.join(",")]]
			end
		end
		
		it "removes them before sending the request" do
			response = client.get("/", connection_specific_fields)
			
			expect(response.status).to be == 200
			expect(response.read).to be == "x-end-to-end"
		end
		
		it "keeps fields listed in the connection field" do
			# The list is controlled by the remote peer, so it must not remove fields added by a proxy, or pseudo-headers:
			response = client.get("/", [["connection", "close, x-end-to-end, :path"], ["x-end-to-end", "value"]])
			
			expect(response.status).to be == 200
			expect(response.read).to be == "x-end-to-end"
		end
		
		it "keeps te: trailers" do
			response = client.get("/", [["te", "trailers"]])
			
			expect(response.read).to be == "te"
		end
	end
	
	with "a response with connection-specific fields" do
		let(:app) do
			fields = connection_specific_fields
			
			Protocol::HTTP::Middleware.for do |request|
				Protocol::HTTP::Response[200, fields, ["Hello"]]
			end
		end
		
		it "removes them before sending the response" do
			response = client.get("/")
			
			expect(response.status).to be == 200
			expect(response.read).to be == "Hello"
			expect(response.headers.fields.map{|name, value| name}).to be == ["x-end-to-end"]
		end
	end
	
	with "trailers with mixed-case names, e.g. from an HTTP/1 peer" do
		let(:app) do
			Protocol::HTTP::Middleware.for do |request|
				headers = Protocol::HTTP::Headers.new([["etag", "before"]])
				headers.trailer!
				headers.add("Keep-Alive", "timeout=5")
				headers.add("ETag", "after")
				
				Protocol::HTTP::Response[200, headers, ["Hello"]]
			end
		end
		
		it "converts the names to lowercase and removes connection-specific fields" do
			response = client.get("/")
			
			expect(response.read).to be == "Hello"
			expect(response.headers.fields).to be == [["etag", "before"], ["etag", "after"]]
		end
	end
end
