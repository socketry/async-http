# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2018-2026, by Samuel Williams.
# Copyright, 2020, by Igor Sidorov.
# Copyright, 2023, by Thomas Morgan.
# Copyright, 2024, by Anton Zhuravsky.
# Copyright, 2025, by Jean Boussier.

require_relative "connection"
require_relative "finishable"

require "async/promise"
require "console/event/failure"
require "protocol/http/body/buffered"

module Async
	module HTTP
		module Protocol
			module HTTP1
				# An HTTP/1 server connection that receives requests and sends responses.
				class Server < Connection
					# Initialize the HTTP/1 server connection.
					def initialize(...)
						super
						
						@ready = Async::Promise.new
					end
					
					# Called when the current request/response cycle completes or the connection is closed, signalling any waiting tasks.
					def closed(error = nil)
						super
						
						# A promise is used (rather than a notification) as it can be resolved from any thread. It is replaced so that the next cycle can be waited on:
						ready = @ready
						@ready = Async::Promise.new
						ready.resolve(nil)
					end
					
					# Write a failure response with the given status code and error class name.
					# @parameter status [Integer] The HTTP status code to send.
					# @parameter error [Exception] The error which caused the request to fail.
					def fail_request(status, error)
						body = ::Protocol::HTTP::Body::Buffered.wrap(error.class.name)
						
						@persistent = false
						write_response(@version, status, {"content-type" => "text/plain; charset=utf-8"})
						write_body(@version, body)
					rescue => error
						# At this point, there is very little we can do to recover:
						Console.debug(self, "Failed to write failure response!", error)
					end
					
					# Read the next incoming request from the connection.
					# @returns [Request | Nil] The next request, or `nil` if the connection is closed.
					def next_request
						# Wait for the current request/response cycle to complete:
						while true
							# The connection may be closed by another thread, which replaces the promise, so it must be captured before checking the state:
							ready = @ready
							
							break if idle?
							return nil if closed? or hijacked?
							
							ready.wait
						end
						
						# Read an incoming request:
						return unless request = Request.read(self)
						
						unless persistent?(request.version, request.method, request.headers)
							@persistent = false
						end
						
						return request
					rescue ::Protocol::HTTP::BadRequest => error
						fail_request(400, error)
						# Conceivably we could retry here, but we don't really know how bad the error is, so it's better to just fail:
						raise
					end
					
					# Server loop.
					def each(task: Task.current)
						task.annotate("Reading #{self.version} requests for #{self.class}.")
						
						while request = next_request
							# We have received complete request (line + headers), so defer stop until the response is generated.
							task.defer_stop do
								if body = request.body
									finishable = Finishable.new(body)
									request.body = finishable
								end
								
								response = yield(request, self)
								version = request.version
								body = response&.body
								
								if hijacked?
									body&.close
									return
								end
								
								# If a response was generated, send it:
								if response
									trailer = response.headers.trailer!
									headers = response.headers.header
									
									# Some operations in this method are long running, that is, it's expected that `body.call(stream)` could literally run indefinitely. In order to facilitate garbage collection, we want to nullify as many local variables before calling the streaming body. This ensures that the garbage collection can clean up as much state as possible during the long running operation, so we don't retain objects that are no longer needed.
									
									if body and protocol = response.protocol
										# We force a 101 response if the protocol is upgraded - HTTP/2 CONNECT will return 200 for success, but this won't be understood by HTTP/1 clients:
										write_response(@version, 101, headers)
										
										# At this point, the request body is hijacked, so we don't want to call #finish below.
										request = nil
										response = nil
										
										if body.stream?
											return body.call(write_upgrade_body(protocol))
										else
											write_upgrade_body(protocol, body)
										end
									elsif response.status == 101
										# This code path is to support legacy behavior where the response status is set to 101, but the protocol is not upgraded. This may not be a valid use case, but it is supported for compatibility. We expect the response headers to contain the `upgrade` header.
										write_response(@version, response.status, headers)
										
										# Same as above:
										request = nil
										response = nil
										
										if body.stream?
											return body.call(write_tunnel_body(version))
										else
											write_tunnel_body(version, body)
										end
									else
										write_response(@version, response.status, headers)
										
										if request.connect? and response.success?
											# Same as above:
											request = nil
											response = nil
											
											if body.stream?
												return body.call(write_tunnel_body(version))
											else
												write_tunnel_body(version, body)
											end
										else
											head = request.head?
											
											# Same as above:
											request = nil
											response = nil
											
											write_body(version, body, head, trailer)
										end
									end
									
									# We are done with the body:
									body = nil
								else
									# If the request failed to generate a response, it was an internal server error:
									write_response(@version, 500, {})
									write_body(version, nil)
									
									request&.finish
								end
								
								if finishable
									finishable.wait(@persistent)
								else
									# Do not remove this line or you will unleash the gods of concurrency hell.
									task.yield
								end
							rescue ::Protocol::HTTP::RemoteError => error
								Console.debug(self, "Remote endpoint disconnected!", exception: error)
								return
							rescue => error
								# We store error (as a local variable) for later use in the ensure block.
								raise
							ensure
								body&.close(error)
							end
						end
					end
				end
			end
		end
	end
end
