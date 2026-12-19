# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2024, by Thomas Morgan.
# Copyright, 2024-2026, by Samuel Williams.

require "async/http/protocol/http"
require "async/http/a_protocol"
require "socket"

describe Async::HTTP::Protocol::HTTP do
	let(:protocol) {subject.default}
	
	with ".default" do
		it "has a default instance" do
			expect(protocol).to be_a Async::HTTP::Protocol::HTTP
		end
		
		it "exposes the supported protocol names" do
			expect(subject.names).to be == ["h2", "http/1.1", "http/1.0"]
		end
	end
	
	with "configured protocols" do
		let(:protocol) {subject.new(http1: Async::HTTP::Protocol::HTTP11, http2: Async::HTTP::Protocol::HTTP2)}
		
		it "exposes their supported protocol names" do
			expect(protocol.names).to be == ["h2", "http/1.1"]
		end
	end
	
	with "#protocol_for" do
		let(:buffer) {StringIO.new}
		
		it "it can detect http/1.1" do
			buffer.write("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
			buffer.rewind
			
			stream = IO::Stream(buffer)
			
			expect(protocol.protocol_for(stream)).to be == Async::HTTP::Protocol::HTTP1
		end
		
		it "it can detect http/2" do
			# This special preface is used to indicate that the client would like to use HTTP/2.
			# https://www.rfc-editor.org/rfc/rfc7540.html#section-3.5
			buffer.write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
			buffer.rewind
			
			stream = IO::Stream(buffer)
			
			expect(protocol.protocol_for(stream)).to be == Async::HTTP::Protocol::HTTP2
		end
		
		with "a request shorter than the HTTP/2 preface" do
			include Sus::Fixtures::Async::ReactorContext
			
			let(:sockets) {Socket.pair(Socket::AF_UNIX, Socket::SOCK_STREAM)}
			
			after do
				sockets.each(&:close)
			end
			
			it "detects http/1 without waiting for more data" do
				# The client is waiting for a response, so no more data will arrive:
				sockets.last.write("GET / HTTP/1.0\r\n\r\n")
				
				stream = IO::Stream(sockets.first)
				
				expect(protocol.protocol_for(stream)).to be == Async::HTTP::Protocol::HTTP1
			end
		end
	end
	
	with "server" do
		include Sus::Fixtures::Async::HTTP::ServerContext
		let(:protocol) {subject}
		
		with "http11 client" do
			it "should make a successful request" do
				response = client.get("/")
				expect(response).to be(:success?)
				expect(response.version).to be == "HTTP/1.1"
				response.read
			end
		end
		
		with "http2 client" do
			def make_client(endpoint, **options)
				options[:protocol] = Async::HTTP::Protocol::HTTP2
				super
			end
			
			it "should make a successful request" do
				response = client.get("/")
				expect(response).to be(:success?)
				expect(response.version).to be == "HTTP/2"
				response.read
			end
		end
	end
end
