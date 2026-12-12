# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2024-2026, by Samuel Williams.
# Copyright, 2026, by Jun Jiang.

require "protocol/http/body/wrapper"
require "async/promise"

module Async
	module HTTP
		module Protocol
			module HTTP1
				# Keeps track of whether a body is being read, and if so, waits for it to be closed.
				class Finishable < ::Protocol::HTTP::Body::Wrapper
					# Initialize the finishable wrapper.
					# @parameter body [Protocol::HTTP::Body::Readable] The body to wrap.
					def initialize(body)
						super(body)
						
						@closed = Async::Promise.new
						@error = nil
						
						@reading = false
					end
					
					# @returns [Boolean] Whether the body has started reading.
					def reading?
						@reading
					end
					
					# Read the next chunk from the body.
					#
					# If the read fails (e.g. the client closed the connection before sending the entire body, or the read timed out), the body is closed with the error, as it can no longer be read to completion. Otherwise {wait} would wait indefinitely for the body to be closed.
					#
					# @returns [String | Nil] The next chunk of data.
					def read
						@reading = true
						
						super
					rescue => error
						# We only rescue `StandardError`, consistent with the rest of the codebase. A read interrupted by a non-standard exception (e.g. `Async::Stop`) does not close the body: the server's own reads are protected by `defer_stop`, and stopping the connection task closes the connection regardless. An application that reads the body in a separate task which is stopped must close the body itself.
						self.close(error)
						
						raise
					end
					
					# Close the body and signal any waiting tasks.
					def close(error = nil)
						super
					ensure
						# Even if closing the underlying body fails, we must not leave {wait} blocked:
						unless @closed.resolved?
							@error = error
							@closed.resolve(true)
						end
					end
					
					# Wait for the body to be fully consumed or discard it.
					# @parameter persistent [Boolean] Whether the connection will be reused.
					def wait(persistent = true)
						if @reading
							@closed.wait
						elsif persistent
							# If the connection can be reused, let's gracefully discard the body:
							self.discard
						else
							# Else, we don't care about the body, so we can close it immediately:
							self.close
						end
					end
					
					# @returns [String] A detailed representation of this finishable body.
					def inspect
						"#<#{self.class} closed=#{@closed} error=#{@error}> | #{super}"
					end
				end
			end
		end
	end
end
