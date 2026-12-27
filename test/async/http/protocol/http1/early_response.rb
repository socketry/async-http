# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "async/http/client"
require "async/http/endpoint"
require "async/http/protocol/http11"
require "async/http/middleware/location_redirector"
require "sus/fixtures/async/reactor_context"
require "sus/fixtures/openssl"

require "protocol/http/body/readable"
require "protocol/http/request"
require "protocol/http/body/buffered"
require "protocol/http/body/rewindable"
require "protocol/http/body/writable"

require "io/endpoint/unix_endpoint"
require "socket"
require "tmpdir"

# A server may respond before it has read the whole request body (RFC 9110 Section 7.5), e.g. to reject it, and then close the connection (RFC 9112 Section 9.3).
describe Async::HTTP::Protocol::HTTP1::Client do
	include Sus::Fixtures::Async::ReactorContext
	
	# A chunked body, large enough that the upload is still in progress when the server responds.
	let(:body_class) do
		Class.new(Protocol::HTTP::Body::Readable) do
			def initialize(size)
				@chunk = ("x" * 64 * 1024).freeze
				@remaining = size
			end
			
			def read
				return nil if @remaining <= 0
				
				@remaining -= @chunk.bytesize
				
				return @chunk
			end
		end
	end
	
	let(:upload_size) {256 * 1024 * 1024}
	
	def upload
		body_class.new(upload_size)
	end
	
	let(:server) {TCPServer.new("127.0.0.1", 0)}
	let(:endpoint) {Async::HTTP::Endpoint.parse("http://127.0.0.1:#{server.addr[1]}", protocol: Async::HTTP::Protocol::HTTP11)}
	let(:client) {Async::HTTP::Client.new(endpoint)}
	
	# The number of connections accepted by the server:
	let(:connections) {Thread::Queue.new}
	
	# Prepare an accepted connection to be served.
	def accept(socket)
		return socket
	end
	
	# Serve each connection with the given block, in a thread, so that the server's socket operations block independently of the client.
	def serve(&block)
		@thread = Thread.new do
			while socket = server.accept
				connections << socket
				
				begin
					socket = accept(socket)
					block.call(socket)
				rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
					# The client closed the connection.
				ensure
					socket.close
				end
			end
		rescue IOError
			# The server was closed.
		end
	end
	
	after do
		client.close
		server.close
		@thread&.join
	end
	
	def read_head(socket)
		head = +""
		head << socket.readpartial(4096) until head.include?("\r\n\r\n")
		
		return head
	end
	
	# Read from the socket until the client closes the connection, or the limit is reached.
	def drain(socket, limit = Float::INFINITY)
		received = 0
		
		while received < limit
			received += socket.readpartial(1024 * 1024).bytesize
		end
		
		return received
	rescue EOFError, Errno::ECONNRESET
		return received
	end
	
	# Read the request body which follows the head, given what was already read with it, and return its size.
	def read_body(socket, head)
		headers, buffer = head.split("\r\n\r\n", 2)
		buffer = buffer.b
		
		if length = headers[/^content-length: (\d+)/i, 1]
			length = Integer(length)
			buffer << socket.readpartial(1024 * 1024) while buffer.bytesize < length
			
			return length
		end
		
		size = 0
		
		while true
			buffer << socket.readpartial(1024 * 1024) until buffer.include?("\r\n")
			line, buffer = buffer.split("\r\n", 2)
			
			chunk_size = line.to_i(16)
			return size if chunk_size == 0
			
			buffer << socket.readpartial(1024 * 1024) while buffer.bytesize < chunk_size + 2
			buffer = buffer.byteslice(chunk_size + 2, buffer.bytesize)
			size += chunk_size
		end
	end
	
	# A body which is written by another task, wrapped so that it can be rewound and sent again:
	def produce(size)
		body = Protocol::HTTP::Body::Writable.new
		chunk = "x" * 64 * 1024
		
		Async do
			(size / chunk.bytesize).times{body.write(chunk)}
			body.close_write
		rescue Protocol::HTTP::Body::Writable::Closed
			# The body was closed before it was completely sent.
		end
		
		return Protocol::HTTP::Body::Rewindable.new(body)
	end
	
	let(:rejected) {"HTTP/1.1 413 Content Too Large\r\nconnection: close\r\ncontent-length: 9\r\n\r\ntoo large"}
	
	it "returns a response which the server sent before closing the connection during the upload" do
		serve do |socket|
			read_head(socket)
			socket.write(rejected)
		end
		
		response = client.post("/", {}, upload)
		
		expect(response.status).to be == 413
		expect(response.read).to be == "too large"
	end
	
	it "opens a new connection for the next request after the output failed, even if the response said the connection persists" do
		serve do |socket|
			read_head(socket)
			
			# The response says the connection persists, but the server closes it:
			socket.write("HTTP/1.1 413 Content Too Large\r\ncontent-length: 9\r\n\r\ntoo large")
		end
		
		response = client.post("/", {}, upload)
		expect(response.status).to be == 413
		expect(response.read).to be == "too large"
		
		response = client.post("/", {}, upload)
		expect(response.status).to be == 413
		expect(response.read).to be == "too large"
		
		expect(connections.size).to be == 2
	end
	
	it "stops sending the body once a rejection says the connection won't persist" do
		received = Thread::Queue.new
		
		serve do |socket|
			read_head(socket)
			socket.write(rejected)
			
			# The server closes the connection in stages (RFC 9112 Section 9.6), reading what the client sends until it closes the connection:
			socket.close_write
			received << drain(socket)
		end
		
		response = client.post("/", {}, upload)
		
		expect(response.status).to be == 413
		expect(response.read).to be == "too large"
		
		# Previously, the whole body was sent:
		expect(received.pop).to be < upload_size / 8
	end
	
	it "reads the body of a rejection which arrives after its head" do
		serve do |socket|
			head = read_head(socket)
			
			# Read some of the body, so that the client is writing it when the rejection arrives:
			received = head.bytesize
			received += socket.readpartial(1024 * 1024).bytesize while received < 4 * 1024 * 1024
			
			socket.write("HTTP/1.1 413 Content Too Large\r\nconnection: close\r\ncontent-length: 9\r\n\r\n")
			
			# Keep reading what the client sends, for a while, before the body of the rejection:
			deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.1
			begin
				socket.readpartial(1024 * 1024) while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
			rescue EOFError
				# The client shut down its output.
			end
			
			socket.write("too large")
			drain(socket)
		end
		
		# Small chunks, which are buffered by the stream before they are sent:
		chunk = "x" * 1000
		body = Protocol::HTTP::Body::Buffered.new(Array.new(256 * 1024){chunk})
		
		response = client.post("/", {}, body)
		expect(response.status).to be == 413
		
		# Previously, after the upload was stopped, reading the body tried to send what was left in the stream's write buffer first, which failed:
		expect(response.read).to be == "too large"
	end
	
	it "keeps sending the body after a successful response which says the connection won't persist" do
		received = Thread::Queue.new
		
		serve do |socket|
			read_head(socket)
			socket.write("HTTP/1.1 200 OK\r\nconnection: close\r\ncontent-length: 2\r\n\r\nOK")
			
			received << drain(socket)
		end
		
		response = client.post("/", {}, body_class.new(8 * 1024 * 1024))
		
		expect(response.status).to be == 200
		expect(response.read).to be == "OK"
		
		# All of the body was sent, except what was read with the head:
		expect(received.pop).to be > 8 * 1024 * 1024 - 4096
	end
	
	it "raises the error if the server closes the connection without responding" do
		serve do |socket|
			read_head(socket)
		end
		
		begin
			client.post("/", {}, upload)
		rescue => error
		end
		
		# The upload failed, or the response could not be read. Previously, the connection was closed while the response was being read, which raised `IOError` (closed stream):
		expect(error).to (be_a(Protocol::HTTP::RemoteError) | be_a(EOFError) | be_a(Errno::ECONNRESET))
	end
	
	# Serve one connection over a UNIX socket with the given handler, in a thread, and yield a client which connects to it.
	def serve_unix(handler)
		Dir.mktmpdir do |directory|
			path = File.join(directory, "server.sock")
			unix_server = UNIXServer.new(path)
			
			thread = Thread.new do
				socket = unix_server.accept
				handler.call(socket)
			rescue IOError, SystemCallError
				# The client or the server closed the connection.
			ensure
				socket&.close
			end
			
			unix_client = Async::HTTP::Client.new(Async::HTTP::Endpoint.parse("http://localhost", IO::Endpoint.unix(path), protocol: Async::HTTP::Protocol::HTTP11))
			
			yield unix_client
		ensure
			unix_client&.close
			unix_server&.close
			thread&.join
		end
	end
	
	it "raises the error reading the response if it is invalid, even if writing failed first" do
		handler = proc do |socket|
			read_head(socket)
			
			# Writing to a UNIX socket fails once the peer won't read from it, but the peer can still write:
			socket.shutdown(Socket::SHUT_RD)
			sleep(0.1)
			socket.write("NOT HTTP\r\n\r\n")
		end
		
		serve_unix(handler) do |unix_client|
			# Previously, `IOError` (closed stream) was raised:
			expect do
				unix_client.post("/", {}, upload)
			end.to raise_exception(Protocol::HTTP1::BadRequest)
		end
	end
	
	it "finishes closing the body when the server rejects it after writing failed" do
		# A body which takes a while to close, e.g. because it is the body of another request, which is reset:
		body = upload
		def body.close(error = nil)
			sleep(0.2)
			@closed = true
		end
		
		handler = proc do |socket|
			read_head(socket)
			
			# Writing fails, depending on the selector, either once the server won't read, or once it closes the connection, and then, while the body is being closed, the client reads the rejection:
			socket.shutdown(Socket::SHUT_RD)
			sleep(0.05)
			socket.write(rejected)
			sleep(0.05)
		end
		
		serve_unix(handler) do |unix_client|
			response = unix_client.post("/", {}, body)
			
			expect(response.status).to be == 413
			expect(response.read).to be == "too large"
			expect(body.instance_variable_get(:@closed)).to be == true
			
			# Previously, stopping the upload interrupted it while it closed the body, so the connection was never released, and closing the client waited for it forever:
			Async::Task.current.with_timeout(5) do
				unix_client.close
			end
		end
	end
	
	it "raises the error of the body if it fails" do
		serve do |socket|
			read_head(socket)
			drain(socket)
		end
		
		body = Protocol::HTTP::Body::Readable.new
		def body.read = raise(ArgumentError, "The body failed!")
		
		expect do
			client.post("/", {}, body)
		end.to raise_exception(ArgumentError, message: be == "The body failed!")
	end
	
	it "closes the connection if the body fails and the stream can't be shut down" do
		serve do |socket|
			read_head(socket)
			drain(socket)
		end
		
		connection = Async::HTTP::Protocol::HTTP11.client(endpoint.connect)
		
		# As if the stream were, e.g., a pipe rather than a socket:
		mock(connection) do |mock|
			mock.replace(:shutdown_socket){|how| false}
		end
		
		body = Protocol::HTTP::Body::Readable.new
		def body.read = raise(ArgumentError, "The body failed!")
		
		request = Protocol::HTTP::Request["POST", "/", {}, body]
		
		expect do
			connection.call(request)
		end.to raise_exception(ArgumentError, message: be == "The body failed!")
		
		expect(connection).to be(:closed?)
	end
	
	# The server rejects the body, and then neither reads nor closes the connection until the client has finished. The client must not wait to flush the rest of the body when it closes the connection.
	def stall_after_rejection
		release = Thread::Queue.new
		
		serve do |socket|
			head = read_head(socket)
			
			# Read some of the body first, so that the client is waiting for the response when the server stops reading, however much the socket buffers:
			received = head.bytesize
			received += socket.readpartial(1024 * 1024).bytesize while received < 4 * 1024 * 1024
			
			socket.write(rejected)
			
			release.pop
		end
		
		start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
		
		# Waiting to flush blocks until the timeout, which interrupts the flush, but closing the connection ignores the error:
		Async::Task.current.with_timeout(10) do
			response = client.post("/", {}, upload)
			
			expect(response.status).to be == 413
			expect(response.read).to be == "too large"
			
			client.close
		end
		
		expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - start).to be < 5
	ensure
		release << true
	end
	
	it "doesn't wait to flush the rest of the body when the server stops reading after a rejection" do
		stall_after_rejection
	end
	
	with "TLS" do
		include Sus::Fixtures::OpenSSL::ValidCertificateContext
		
		let(:server_context) do
			OpenSSL::SSL::SSLContext.new.tap do |context|
				context.cert = certificate
				context.key = key
			end
		end
		
		let(:client_context) do
			OpenSSL::SSL::SSLContext.new.tap do |context|
				context.cert_store = certificate_store
				context.verify_mode = OpenSSL::SSL::VERIFY_PEER
			end
		end
		
		let(:endpoint) {Async::HTTP::Endpoint.parse("https://localhost:#{server.addr[1]}", protocol: Async::HTTP::Protocol::HTTP11, ssl_context: client_context)}
		
		def accept(socket)
			socket = OpenSSL::SSL::SSLSocket.new(socket, server_context)
			socket.sync_close = true
			socket.accept
			
			return socket
		end
		
		# OpenSSL buffers the part of a record which it could not write, and flushes it when the connection is closed:
		it "doesn't wait to flush the rest of the body when the server stops reading after a rejection" do
			stall_after_rejection
		end
	end
	
	it "doesn't send a truncated body when a request is retried after the upload was interrupted" do
		received = Thread::Queue.new
		
		serve do |socket|
			head = read_head(socket)
			
			if connections.size == 1
				# Read some of the body, and close the connection without responding:
				socket.readpartial(64 * 1024)
			else
				# This fails unless the whole body is received:
				received << read_body(socket, head)
				socket.write("HTTP/1.1 200 OK\r\nconnection: close\r\ncontent-length: 2\r\n\r\nOK")
			end
		end
		
		# The connections which the client opens, counted by the client, as the server may not have accepted the last one when the request fails:
		attempts = 0
		mock(endpoint) do |mock|
			mock.before(:connect){attempts += 1}
		end
		
		# A PUT request is idempotent, so it is retried. The part of the body which was already sent can be sent again, but the rest of it was lost when the upload was interrupted, so the retry fails, rather than send part of the body as if it were all of it:
		expect do
			client.put("/", {}, produce(64 * 1024 * 1024))
		end.to raise_exception(Async::HTTP::Protocol::HTTP1::Client::IncompleteBodyError)
		
		expect(attempts).to be == 2
		expect(received).to be(:empty?)
	end
	
	with "a redirect which says the connection won't persist" do
		let(:redirector) {Async::HTTP::Middleware::LocationRedirector.new(client)}
		
		def serve_redirect
			serve do |socket|
				head = read_head(socket)
				
				if head.start_with?("POST / ")
					socket.write("HTTP/1.1 307 Temporary Redirect\r\nlocation: /other\r\nconnection: close\r\ncontent-length: 0\r\n\r\n")
					socket.close_write
					drain(socket)
				else
					received = read_body(socket, head).to_s
					socket.write("HTTP/1.1 200 OK\r\nconnection: close\r\ncontent-length: #{received.bytesize}\r\n\r\n#{received}")
				end
			end
		end
		
		it "sends all of a buffered body again" do
			serve_redirect
			
			chunks = Array.new(256){"x" * 1024 * 1024}
			response = redirector.post("/", {}, Protocol::HTTP::Body::Buffered.new(chunks))
			
			expect(response.status).to be == 200
			expect(response.read).to be == (256 * 1024 * 1024).to_s
		end
		
		it "fails to send a streaming body again, once part of it was not sent" do
			serve_redirect
			
			expect do
				redirector.post("/", {}, produce(256 * 1024 * 1024))
			end.to raise_exception(Async::HTTP::Protocol::HTTP1::Client::IncompleteBodyError)
		end
	end
end
