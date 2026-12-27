# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2018-2026, by Samuel Williams.

require_relative "connection"

require "protocol/http/body/wrapper"

module Async
	module HTTP
		module Protocol
			module HTTP1
				# An HTTP/1 client connection that sends requests and reads responses.
				class Client < Connection
					# Raised by a request body which was closed before it was completely sent, e.g. because the server responded that it doesn't want the rest of it. A body which can be rewound then fails with this error if it is sent again, e.g. on a retry or a redirect, rather than appearing to end where it was stopped.
					class IncompleteBodyError < ::Protocol::HTTP::Error
					end
					
					# Wraps a request body while it is written to the connection.
					class Upload < ::Protocol::HTTP::Body::Wrapper
						# The number of bytes to read between yielding to other tasks.
						BUDGET = 1024 * 1024
						
						# Initialize the wrapper.
						#
						# @parameter body [Protocol::HTTP::Body::Readable] The body to wrap.
						# @parameter budget [Integer] The number of bytes to read between yielding to other tasks.
						def initialize(body, budget = BUDGET)
							super(body)
							
							@budget = budget
							@remaining = budget
							
							@offset = 0
							@complete = false
							@failed = false
							@closing = false
						end
						
						# @returns [Boolean] Whether the body is being closed, or was closed.
						def closing?
							@closing
						end
						
						# Read the next chunk. Once the budget is spent, yield to other tasks first, so that a response which arrives during the upload is read, even if writing to the connection never has to wait.
						#
						# @returns [String | Nil] The next chunk, or `nil` at the end of the body.
						def read
							if @remaining <= 0
								@remaining = @budget
								Fiber.scheduler.yield
							end
							
							if chunk = super
								@remaining -= chunk.bytesize
								@offset += chunk.bytesize
							else
								@complete = true
							end
							
							return chunk
						rescue
							@failed = true
							raise
						end
						
						# Close the body. If it was not completely read, e.g. because writing it failed or was stopped, it is closed with {IncompleteBodyError}, whose cause is the error which caused writing to fail, if any. If the body itself failed, it is closed with its own error.
						#
						# @parameter error [Exception | Nil] The error which caused the body to be closed, if any.
						def close(error = nil)
							@closing = true
							
							unless @failed or complete?
								error = incomplete(error)
							end
							
							super(error)
						end
						
						private
						
						def complete?
							return true if @complete or @body.empty?
							
							# All of the body was read, although the end of it was not, e.g. because the producer of the body has not closed it yet:
							if length = @body.length
								return @offset >= length
							end
							
							return false
						end
						
						def incomplete(cause)
							raise IncompleteBodyError, "The request body was not completely sent!", cause: cause
						rescue IncompleteBodyError => error
							return error
						end
					end
					
					# Initialize the HTTP/1 client connection.
					def initialize(...)
						super
						
						@pool = nil
					end
					
					attr_accessor :pool
					
					# Called when the connection is closed, releasing it back to the pool.
					def closed(error = nil)
						super
						
						if pool = @pool
							@pool = nil
							# If the connection is not reusable, this will retire it from the connection pool and invoke `#close`.
							pool.release(self)
						end
					end
					
					# Used by the client to send requests to the remote server.
					#
					# The request body is written while the response is read, as the server may respond before it has read the whole body. If writing to the connection fails, e.g. because the server responded and closed the connection, the response which the server sent is still read and returned; the error is raised only if no response can be read. If the body itself fails, the connection is closed, and the body's error is raised. Once a response with a status of 300 or more says that the connection won't persist, the rest of the body is not sent (RFC 9112 Section 9.5), and the body is closed with {IncompleteBodyError}. Over TLS, once writing fails, OpenSSL may not read the response which the server sent, depending on how the server closed the connection, in which case the error is raised.
					#
					# @parameter request [Protocol::HTTP::Request] The request to send.
					# @returns [Response] The response.
					def call(request, task: Task.current)
						# Mark the start of the trailers:
						trailer = request.headers.trailer!
						headers = request.headers.header
						
						# We carefully interpret https://tools.ietf.org/html/rfc7230#section-6.3.1 to implement this correctly.
						target = request.path
						authority = request.authority
						
						# If we are using a CONNECT request, we need to use the authority as the target:
						if request.connect?
							target = authority
							authority = nil
						end
						
						# The task writing the request body, if any, the error which caused writing the request to fail, if any, and the message body being written, if any:
						upload = upload_error = upload_body = nil
						
						# Whether the request body is a message body which can end early, rather than a tunnel or an upgraded stream:
						early = false
						
						write_request(authority, request.method, target, @version, headers)
						
						if request.body?
							body = request.body
							
							if protocol = request.protocol
								# This is a very tricky apect of handling HTTP/1 upgrade connections. In theory, this approach is a bit inefficient, because we spin up a task just to handle writing to the underlying stream when we could be writing to the stream directly. But we need to maintain some level of compatibility with HTTP/2. Additionally, we don't know if the upgrade request will be accepted, so starting to write the body at this point needs to be handled with care.
								upload = task.async(annotation: "Upgrading request...") do
									write_upgrade_body(protocol, body)
								rescue => error
									upload_error = error
									upload_failed(error)
								end
							elsif request.connect?
								upload = task.async(annotation: "Tunnneling request...") do
									write_tunnel_body(@version, body)
								rescue => error
									upload_error = error
									upload_failed(error)
								end
							else
								upload_body = Upload.new(body)
								
								upload = task.async(annotation: "Streaming request...") do
									# Once we start writing the body, we can't recover if the request fails. That's because the body might be generated dynamically, streaming, etc.
									write_body(@version, upload_body, false, trailer)
								rescue => error
									upload_error = error
									upload_failed(error)
								end
								
								early = true
							end
						elsif protocol = request.protocol
							write_upgrade_body(protocol)
						else
							write_body(@version, request.body, false, trailer)
						end
						
						response = Response.read(self, request)
						
						# The server does not want the rest of the body, so stop sending it (RFC 9112 Section 9.5). A successful response, which says that the connection won't persist, might still need the body, e.g. a stream which echoes the request body back, so in that case the body is still sent:
						if early and response.status >= 300 and !persistent?(response.version, request.method, response.headers)
							stop_upload(upload, upload_error, upload_body)
						end
						
						return response
					rescue => error
						stop_upload(upload, upload_error, upload_body) if upload
						
						self.close(error)
						
						# If the body failed, the connection was closed because of it. If writing to the connection failed, that's why no response could be read, if the connection was closed:
						if upload_error and (!write_error or closed_error?(error))
							raise upload_error
						else
							raise
						end
					end
					
					private
					
					# Whether the error means that the connection was closed, rather than, e.g., that the response was invalid.
					#
					# @parameter error [Exception] The error which caused reading the response to fail.
					# @returns [Boolean] Whether the connection was closed.
					def closed_error?(error)
						return false if error.is_a?(::IO::TimeoutError)
						
						error.is_a?(EOFError) or error.is_a?(IOError) or error.is_a?(SystemCallError) or error.is_a?(::Protocol::HTTP::RemoteError)
					end
					
					# Stop writing the request body, and wait until the task writing it has finished, so that the state of the connection is settled, e.g. the output has ended, before the response is returned or the connection is closed. If the task was still writing, the output of the underlying socket is shut down, so that closing the connection doesn't wait to flush the rest of the body to a server which may not read it.
					#
					# Once writing has failed, or the body is being closed, the task is finishing, e.g. closing the body or the connection, which must not be interrupted, so it is only waited for.
					#
					# @parameter upload [Async::Task] The task writing the request body.
					# @parameter upload_error [Exception | Nil] The error which caused writing the request body to fail, if it failed.
					# @parameter upload_body [Upload | Nil] The message body being written, if any.
					def stop_upload(upload, upload_error = nil, upload_body = nil)
						return unless upload.running?
						
						unless upload_error or write_error or upload_body&.closing?
							upload.stop
						end
						
						begin
							upload.wait
						rescue
							# The task failed while handling the failure to write the body, e.g. closing the connection failed, but the caller is told about the original error.
						end
						
						if shutdown_socket(::Socket::SHUT_WR)
							# Discard what's left of the body in the stream's write buffer, which can no longer be sent, so that reading the response doesn't try to flush it first. The stream clears its write buffer even if flushing it fails:
							begin
								@stream&.flush
							rescue
								# The output was shut down.
							end
						end
					end
					
					# Handle a failure to write the request body.
					#
					# If writing to the connection failed, the connection won't persist, but a response which the server already sent can still be read, so the connection is left open for reading. Otherwise, the body failed, and the request can't be completed, so the connection is shut down, and closed by whoever reads from it next.
					#
					# @parameter error [Exception] The error which caused writing the request body to fail.
					def upload_failed(error)
						unless write_error
							# Closing the socket doesn't wake a task which is waiting to read the response from it on all versions of Ruby (e.g. 3.4 with epoll), even just after shutting it down, so the socket is only shut down, and whoever reads from it next gets end of file, and closes the connection. A stream which can't be shut down is closed:
							unless shutdown_socket(::Socket::SHUT_RDWR)
								self.close(error)
							end
						end
					end
					
					# Shut down the underlying socket, if the stream is a socket; a stream which isn't, e.g. a pipe, can't be shut down.
					#
					# @parameter how [Integer] Which direction to shut down, e.g. `Socket::SHUT_WR`.
					# @returns [Boolean] Whether the stream is a socket.
					def shutdown_socket(how)
						return false unless (io = @stream&.to_io).is_a?(::BasicSocket)
						
						begin
							io.shutdown(how)
						rescue IOError, SystemCallError
							# The connection was already closed.
						end
						
						return true
					end
				end
			end
		end
	end
end
