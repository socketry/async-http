# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/protocol/http11"

require "sus/fixtures/async/http/server_context"

describe Async::HTTP::Protocol::HTTP11 do
	include Sus::Fixtures::Async::ReactorContext
	include Sus::Fixtures::Async::HTTP::ServerContext
	
	let(:protocol) {subject}
	
	# Read the request body chunk by chunk (as `Protocol::Rack::Input` does), and respond with 400 if the client aborts the upload:
	let(:app) do
		Protocol::HTTP::Middleware.for do |request|
			begin
				while request.body.read
				end
				
				Protocol::HTTP::Response[200, {}, ["ok"]]
			rescue EOFError
				Protocol::HTTP::Response[400, {}, ["incomplete"]]
			end
		end
	end
	
	def around
		current = Console.logger.level
		Console.logger.fatal!
		
		super
	ensure
		Console.logger.level = current
	end
	
	# Send a request that announces a body of 4000 bytes, send the given part of it, and then half-close the connection (FIN), and read the response until the server closes the connection.
	def abort_upload(body, connection: "close")
		socket = client_endpoint.connect
		
		socket.write(
			"POST / HTTP/1.1\r\nHost: localhost\r\nConnection: #{connection}\r\n" \
			"Content-Type: application/octet-stream\r\nContent-Length: 4000\r\n\r\n" + body
		)
		socket.close_write
		
		buffer = String.new
		
		# If the server never closes the connection, this will time out:
		Async::Task.current.with_timeout(2) do
			loop do
				buffer << socket.readpartial(1024)
			end
		rescue EOFError
			# The server closed the connection.
		end
		
		return buffer
	ensure
		socket&.close
	end
	
	it "closes the connection when the client aborts after part of the body" do
		response = abort_upload("B" * 100)
		
		expect(response).to be =~ /\AHTTP\/1.1 400/
	end
	
	it "closes the connection when the client aborts after the headers" do
		response = abort_upload("")
		
		expect(response).to be =~ /\AHTTP\/1.1 400/
	end
	
	it "closes a persistent connection when the client aborts" do
		response = abort_upload("B" * 100, connection: "keep-alive")
		
		expect(response).to be =~ /\AHTTP\/1.1 400/
	end
	
	it "can still serve requests after aborted uploads" do
		10.times{abort_upload("B" * 100)}
		
		response = client.post("/", {}, ["Hello World"])
		expect(response.status).to be == 200
		expect(response.read).to be == "ok"
	ensure
		response&.close
	end
end
