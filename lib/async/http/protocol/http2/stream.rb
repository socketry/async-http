# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2018-2026, by Samuel Williams.
# Copyright, 2022, by Marco Concetto Rudilosso.
# Copyright, 2023, by Thomas Morgan.

require "protocol/http2/stream"

require_relative "input"
require_relative "output"

module Async
	module HTTP
		module Protocol
			module HTTP2
				# An HTTP/2 stream that manages headers, input data, and output data for a single request/response exchange.
				class Stream < ::Protocol::HTTP2::Stream
					# Initialize the stream state.
					def initialize(*)
						super
						
						@headers = nil
						
						@pool = nil
						
						# Input buffer, reading request body, or response body (receive_data):
						@length = nil
						@input = nil
						
						# The application can close its input before the peer finishes sending. HTTP/2 cannot close only the receiving side of a stream, so incoming data is discarded until local output also finishes. At that point, a no-error reset terminates the remaining wire stream.
						@input_closed = false
						
						# Output buffer, writing request body or response body (window_updated):
						@output = nil
					end
					
					attr_accessor :headers
					
					attr_accessor :pool
					
					attr :input
					
					# Connection-specific fields, which must not be sent in HTTP/2 (RFC 9113 Section 8.2.2).
					CONNECTION_SPECIFIC_FIELDS = Set["connection", "keep-alive", "proxy-connection", "transfer-encoding", "upgrade"].freeze
					
					# Add a header to the stream, validating against HTTP/2 constraints.
					# @parameter key [String] The header name.
					# @parameter value [String] The header value.
					def add_header(key, value, trailer: false)
						if key == CONNECTION
							raise ::Protocol::HTTP2::HeaderError, "Connection header is not allowed!"
						elsif key.start_with? ":"
							raise ::Protocol::HTTP2::HeaderError, "Invalid pseudo-header #{key}!"
						elsif key =~ /[A-Z]/
							raise ::Protocol::HTTP2::HeaderError, "Invalid upper-case characters in header #{key}!"
						else
							@headers.add(key, value, trailer: trailer)
						end
					end
					
					# Convert field names to lowercase, and remove connection-specific fields, before sending a header block, e.g. when proxying an HTTP/1 message to an HTTP/2 peer (RFC 9113 Section 8.2.2).
					#
					# SECURITY: Fields listed in the `connection` field are deliberately not removed here. The list is controlled by the remote peer, and by this point a proxy may have added its own fields, so `connection: x-forwarded-for` would remove a field the proxy relies on. Proxies must remove the listed fields when they receive the message, before adding their own.
					#
					# @parameter headers [Array | Protocol::HTTP::Headers::Merged] The header fields to send.
					# @parameter flags [Integer] The frame flags.
					private def write_headers(headers, flags = 0)
						fields = []
						
						headers.each do |name, value|
							# Field names must be lowercase in HTTP/2 (RFC 9113 Section 8.2.1), but trailers can have the names given by an HTTP/1 peer:
							name = name.to_s.downcase
							
							fields << [name, value] unless connection_specific_field?(name, value)
						end
						
						super(fields, flags)
					end
					
					# @parameter name [String] The field name.
					# @parameter value [String] The field value.
					# @returns [Boolean] Whether the field must not be sent in HTTP/2. The only value permitted for `te` is `trailers`.
					private def connection_specific_field?(name, value)
						CONNECTION_SPECIFIC_FIELDS.include?(name) or (name == TE and !value.to_s.strip.casecmp?("trailers"))
					end
					
					# Process trailing headers received after the body.
					# @parameter headers [Array] The trailing header key-value pairs.
					# @parameter end_stream [Boolean] Whether the stream ends after these headers.
					def receive_trailing_headers(headers, end_stream)
						headers.each do |key, value|
							# SECURITY: Trailers join the headers unmarked. This is not a smuggling vector: `trailer: true` admits only fields whose policy permits trailers, and position does not change what those fields mean.
							add_header(key, value, trailer: true)
						end
					end
					
					# Process an incoming HEADERS frame, dispatching to initial or trailing header handling.
					# @parameter frame [Protocol::HTTP2::HeadersFrame] The headers frame to process.
					def process_headers(frame)
						if @headers.nil?
							self.receive_initial_headers(super, frame.end_stream?)
						elsif frame.end_stream?
							self.receive_trailing_headers(super, frame.end_stream?)
						else
							# The headers must still be decoded to keep the HPACK state synchronized, but the message is malformed (RFC 9113 §8.1.1), so they are discarded:
							super
							
							return reset_stream_with_protocol_error("Received additional headers without end of stream!")
						end
						
						if @input and frame.end_stream?
							@input.close_write
						end
					rescue ::Protocol::HTTP::InvalidTrailerError => error
						Console.warn(self, error)
						
						send_reset_stream(::Protocol::HTTP2::Error::PROTOCOL_ERROR)
					rescue ::Protocol::HTTP2::HeaderError => error
						Console.debug(self, "Error while processing headers!", error)
						
						send_reset_stream(error.code)
					end
					
					# @returns [Input | Nil] The input body for this stream, if available.
					def wait_for_input
						return @input
					end
					
					# Prepare the input stream which will be used for incoming data frames.
					# @return [Input] the input body.
					def prepare_input(length)
						if @input.nil?
							@input = Input.new(self, length)
						else
							raise ArgumentError, "Input body already prepared!"
						end
					end
					
					# Update the local flow control window after receiving data.
					# @parameter frame [Protocol::HTTP2::DataFrame] The received data frame.
					def update_local_window(frame)
						consume_local_window(frame)
						
						# This is done on demand in `Input#read`:
						# request_window_update
					end
					
					# Process an incoming DATA frame and write it to the input body.
					# @parameter frame [Protocol::HTTP2::DataFrame] The data frame to process.
					# @returns [String] The unpacked data.
					def process_data(frame)
						data = frame.unpack
						
						if input = @input
							unless data.empty?
								input.write(data)
							end
							
							if frame.end_stream?
								input.close_write
							end
						else
							# The application has closed the input, so discard incoming data while maintaining flow control for the stream.
							request_window_update
						end
						
						return data
					rescue ::Protocol::HTTP2::ProtocolError
						raise
					rescue # Anything else...
						send_reset_stream(::Protocol::HTTP2::Error::INTERNAL_ERROR)
					end
					
					# Close the application-facing receiving side of the stream. While local output remains active, incoming data is discarded with flow-control updates. Once local output is also closed, the remaining wire stream is terminated without an error.
					# @parameter input [Input] The input body being closed.
					# @parameter error [Exception | Nil] The error which closed the input.
					def finish_input(input, error = nil)
						if @input.equal?(input)
							@input = nil
							@input_closed = true
							
							if error
								send_reset_stream(::Protocol::HTTP2::Error::INTERNAL_ERROR)
							else
								close_if_finished
							end
						end
					end
					
					# Set the body and begin sending it.
					def send_body(body, trailer = nil)
						@output = Output.new(self, body, trailer)
						
						@output.start
					end
					
					# Called when the output terminates normally.
					def finish_output(error = nil)
						return if self.closed?
						
						trailer = @output&.trailer
						
						@output = nil
						
						if error
							send_reset_stream(::Protocol::HTTP2::Error::INTERNAL_ERROR)
						else
							# Write trailer?
							if trailer&.any?
								send_headers(trailer, ::Protocol::HTTP2::END_STREAM)
							else
								send_data(nil, ::Protocol::HTTP2::END_STREAM)
							end
						end
					end
					
					# Called when the flow control window is updated.
					# @parameter size [Integer] The new window size.
					# @returns [Boolean] Always returns `true`.
					def window_updated(size)
						super
						
						@output&.window_updated(size)
						
						return true
					end
					
					# Send headers and apply any pending application-side closure.
					def send_headers(...)
						result = super
						close_if_finished
						return result
					end
					
					# Send data and apply any pending application-side closure.
					def send_data(...)
						result = super
						close_if_finished
						return result
					end
					
					# When the stream transitions to the closed state, this method is called. There are roughly two ways this can happen:
					# - A frame is received which causes this stream to enter the closed state. This method will be invoked from the background reader task.
					# - A frame is sent which causes this stream to enter the closed state. This method will be invoked from that task.
					# While the input stream is relatively straight forward, the output stream can trigger the second case above
					def closed(error)
						super
						
						if input = @input
							@input = nil
							input.close_write(error)
						end
						
						if output = @output
							@output = nil
							
							if error
								output.stop(error)
							else
								output.close_stream
							end
						end
						
						if pool = @pool and @connection
							pool.release(@connection)
						end
						
						return self
					end
					
					private
					
					# Reset the stream because the remote peer sent a malformed message, failing the input body so that a partially received body is not mistaken for a complete one.
					# @parameter error [Protocol::HTTP2::StreamError] The error describing the malformed message.
					def reset_stream(error)
						if input = @input
							@input = nil
							input.close_write(error)
						end
						
						send_reset_stream(error.code)
					end
					
					# Reset the stream because the remote peer sent a malformed message, which is a stream error of type `PROTOCOL_ERROR` (RFC 9113 Section 8.1.1).
					# @parameter message [String] The reason for the reset.
					def reset_stream_with_protocol_error(message)
						reset_stream(::Protocol::HTTP2::StreamError.new(message, ::Protocol::HTTP2::Error::PROTOCOL_ERROR))
					end
					
					# If both application-facing directions are closed but the peer has not finished, terminate the remaining wire stream without an error.
					def close_if_finished
						if @input_closed && @state == :half_closed_local
							send_reset_stream(::Protocol::HTTP2::Error::NO_ERROR)
						end
					end
				end
			end
		end
	end
end
