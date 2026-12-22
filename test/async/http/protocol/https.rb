# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2025-2026, by Samuel Williams.

require "async/http/protocol/https"
require "async/http/a_protocol"

describe Async::HTTP::Protocol::HTTPS do
	let(:protocol) {subject.default}
	
	with ".default" do
		it "has a default instance" do
			expect(protocol).to be_a Async::HTTP::Protocol::HTTPS
		end
		
		it "supports http/1.0" do
			expect(protocol.names).to be(:include?, "http/1.0")
		end
		
		it "supports http/1.1" do
			expect(protocol.names).to be(:include?, "http/1.1")
		end
		
		it "supports h2" do
			expect(protocol.names).to be(:include?, "h2")
		end
	end
	
	with "#protocol_for" do
		let(:buffer) {StringIO.new}
		
		it "can detect http/1.0" do
			stream = IO::Stream(buffer)
			expect(stream).to receive(:alpn_protocol).and_return("http/1.0")
			
			expect(protocol.protocol_for(stream)).to be == Async::HTTP::Protocol::HTTP10
		end
		
		it "it can detect http/1.1" do
			stream = IO::Stream(buffer)
			expect(stream).to receive(:alpn_protocol).and_return("http/1.1")
			
			expect(protocol.protocol_for(stream)).to be == Async::HTTP::Protocol::HTTP11
		end
		
		it "it can detect http/2" do
			stream = IO::Stream(buffer)
			expect(stream).to receive(:alpn_protocol).and_return("h2")
			
			expect(protocol.protocol_for(stream)).to be == Async::HTTP::Protocol::HTTP2
		end
		
		it "fails for unknown protocols" do
			stream = IO::Stream(buffer)
			expect(stream).to receive(:alpn_protocol).and_return("unknown")
			
			expect do
				protocol.protocol_for(stream)
			end.to raise_exception(ArgumentError, message: be =~ /Could not determine protocol/)
		end
	end
	
	# A protocol which records how connections are created.
	let(:custom_protocol) do
		Object.new.tap do |protocol|
			def protocol.client(peer, **options) = [:client, peer, options]
			def protocol.server(peer, **options) = [:server, peer, options]
		end
	end
	
	let(:peer) do
		Object.new.tap do |peer|
			def peer.alpn_protocol = "custom"
		end
	end
	
	with "custom handlers" do
		let(:protocol) {subject.new({"custom" => custom_protocol}, custom_protocol => {value: 1, other: 3})}
		
		it "uses the given handlers" do
			expect(protocol.names).to be == ["custom"]
			expect(protocol.protocol_for(peer)).to be == custom_protocol
		end
		
		it "does not use the default handlers" do
			stream = IO::Stream(StringIO.new)
			expect(stream).to receive(:alpn_protocol).and_return("h2")
			
			expect do
				protocol.protocol_for(stream)
			end.to raise_exception(ArgumentError)
		end
		
		it "uses HTTP/1.1 if no protocol was negotiated" do
			peer = Object.new
			def peer.alpn_protocol = nil
			
			expect(protocol.protocol_for(peer)).to be == Async::HTTP::Protocol::HTTP11
		end
		
		it "creates clients with the configured options" do
			expect(protocol.client(peer)).to be == [:client, peer, {value: 1, other: 3}]
		end
		
		it "creates servers with the configured options" do
			expect(protocol.server(peer)).to be == [:server, peer, {value: 1, other: 3}]
		end
		
		it "ignores explicitly given nil options" do
			expect(protocol.client(peer, custom_protocol => nil)).to be == [:client, peer, {value: 1, other: 3}]
		end
		
		it "merges explicitly given options with the configured options" do
			expect(protocol.server(peer, custom_protocol => {value: 2})).to be == [:server, peer, {value: 2, other: 3}]
		end
	end
	
	with "#add" do
		let(:protocol) {subject.new}
		
		it "can add a protocol handler" do
			protocol.add("custom", custom_protocol, value: 1)
			
			expect(protocol.names).to be(:include?, "custom")
			expect(protocol.client(peer)).to be == [:client, peer, {value: 1}]
		end
		
		it "does not modify the default handlers" do
			protocol.add("custom", custom_protocol)
			
			expect(subject::HANDLERS).not.to have_keys("custom")
			expect(subject.default.names).not.to be(:include?, "custom")
		end
		
		it "copies frozen handlers rather than modifying them" do
			handlers = {"custom" => custom_protocol}.freeze
			protocol = subject.new(handlers)
			
			protocol.add("other", custom_protocol)
			
			expect(protocol.names).to be == ["custom", "other"]
			expect(handlers).not.to have_keys("other")
		end
		
		it "modifies unfrozen handlers in place" do
			handlers = {"custom" => custom_protocol}
			protocol = subject.new(handlers)
			
			protocol.add("other", custom_protocol)
			
			expect(handlers).to have_keys("other")
		end
		
		it "accepts nil options for the protocol" do
			protocol = subject.new({"custom" => custom_protocol}, custom_protocol => nil)
			
			expect(protocol.server(peer)).to be == [:server, peer, {}]
		end
	end
	
	with "HANDLERS" do
		it "is frozen" do
			expect(subject::HANDLERS).to be(:frozen?)
		end
	end
end
