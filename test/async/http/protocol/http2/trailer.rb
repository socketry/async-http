# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http2"
require "sus/fixtures/async/http"

describe Async::HTTP::Protocol::HTTP2 do
	include Sus::Fixtures::Async::HTTP::ServerContext
	
	let(:protocol) {subject}
	
	with "a trailer with a mixed-case name" do
		# Trailers are often forwarded from an HTTP/1 peer, with the names as given, e.g. `ETag`:
		let(:response_received) {Async::Promise.new}
		
		let(:app) do
			Protocol::HTTP::Middleware.for do |request|
				headers = Protocol::HTTP::Headers.new
				headers.add("trailer", "ETag")
				
				body = Async::HTTP::Body::Writable.new
				
				Async do
					body.write("Hello World")
					
					# Wait until the headers have been sent, so that the field is sent as a trailer:
					response_received.wait
					headers.add("ETag", "abcd")
					
					body.close_write
				end
				
				Protocol::HTTP::Response[200, headers, body]
			end
		end
		
		it "converts the name to lowercase" do
			response = client.get("/")
			expect(response.headers).not.to have_keys("etag")
			
			response_received.resolve(true)
			
			expect(response.read).to be == "Hello World"
			expect(response.headers["etag"]).to be == "abcd"
		end
	end
end
