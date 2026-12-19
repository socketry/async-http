# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2018-2026, by Samuel Williams.
# Copyright, 2021-2022, by Adam Daniels.
# Copyright, 2024, by Thomas Morgan.

require "async/http/endpoint"

describe Async::HTTP::Endpoint do
	it "should fail to parse relative url" do
		expect do
			subject.parse("/foo/bar")
		end.to raise_exception(ArgumentError, message: be =~ /absolute/)
	end
	
	with "#port" do
		let(:url_string) {"https://localhost:9292"}
		
		it "extracts port from URL" do
			endpoint = Async::HTTP::Endpoint.parse(url_string)
			
			expect(endpoint).to have_attributes(port: be == 9292)
		end
		
		it "extracts port from options" do
			endpoint = Async::HTTP::Endpoint.parse(url_string, port: 9000)
			
			expect(endpoint).to have_attributes(port: be == 9000)
		end
	end
	
	with "#hostname" do
		describe Async::HTTP::Endpoint.parse("https://127.0.0.1:9292") do
			it "has correct hostname" do
				expect(subject).to have_attributes(hostname: be == "127.0.0.1")
			end
			
			it "should be connecting to 127.0.0.1" do
				expect(subject.endpoint).to be_a ::IO::Endpoint::SSLEndpoint
				expect(subject.endpoint).to have_attributes(hostname: be == "127.0.0.1")
				expect(subject.endpoint.endpoint).to have_attributes(hostname: be == "127.0.0.1")
			end
		end
		
		describe Async::HTTP::Endpoint.parse("https://127.0.0.1:9292", hostname: "localhost") do
			it "has correct hostname" do
				expect(subject).to have_attributes(hostname: be == "localhost")
				expect(subject).not.to be(:localhost?)
			end
			
			it "should be connecting to localhost" do
				expect(subject.endpoint).to be_a ::IO::Endpoint::SSLEndpoint
				expect(subject.endpoint).to have_attributes(hostname: be == "127.0.0.1")
				expect(subject.endpoint.endpoint).to have_attributes(hostname: be == "localhost")
			end
		end
	end
	
	with "#tls_configuration" do
		let(:tls_configuration) do
			IO::Endpoint::TLS::Configuration.new(verification: :none)
		end
		
		it "forwards the TLS configuration to the SSL endpoint" do
			endpoint = subject.parse("https://example.com", tls_configuration: tls_configuration)
			ssl_endpoint = endpoint.endpoint
			
			expect(endpoint.tls_configuration).to be_equal(tls_configuration)
			expect(ssl_endpoint).to be_a(IO::Endpoint::SSLEndpoint)
			expect(ssl_endpoint.tls_configuration).to be_equal(tls_configuration)
			expect(ssl_endpoint.context.verify_mode).to be == OpenSSL::SSL::VERIFY_NONE
			expect(ssl_endpoint.endpoint.options).not.to be(:key?, :tls_configuration)
		end
	end
	
	with ".for" do
		describe Async::HTTP::Endpoint.for("http", "localhost") do
			it "should have correct attributes" do
				expect(subject).to have_attributes(
					scheme: be == "http",
					hostname: be == "localhost",
					path: be == "/"
				)
				
				expect(subject).not.to be(:secure?)
			end
		end
		
		describe Async::HTTP::Endpoint.for("http", "localhost", "/foo") do
			it "should have correct attributes" do
				expect(subject).to have_attributes(
					scheme: be == "http",
					hostname: be == "localhost",
					path: be == "/foo"
				)
				
				expect(subject).not.to be(:secure?)
			end
		end
		
		with "invalid scheme" do
			it "should raise an argument error" do
				expect do
					Async::HTTP::Endpoint.for("foo", "localhost")
				end.to raise_exception(ArgumentError, message: be =~ /Unsupported scheme: "foo"/)
				
				expect do
					Async::HTTP::Endpoint.for(:http, "localhost", "/foo")
				end.to raise_exception(ArgumentError, message: be =~ /Unsupported scheme: :http/)
			end
		end
	end
	
	with "#secure?" do
		describe Async::HTTP::Endpoint.parse("http://localhost") do
			it "should not be secure" do
				expect(subject).not.to be(:secure?)
			end
		end
		
		describe Async::HTTP::Endpoint.parse("https://localhost") do
			it "should be secure" do
				expect(subject).to be(:secure?)
			end
		end
		
		with "scheme: https" do
			describe Async::HTTP::Endpoint.parse("http://localhost", scheme: "https") do
				it "should be secure" do
					expect(subject).to be(:secure?)
				end
			end
		end
	end
	
	with "#localhost?" do
		describe Async::HTTP::Endpoint.parse("http://localhost") do
			it "should be localhost" do
				expect(subject).to be(:localhost?)
			end
		end
		
		describe Async::HTTP::Endpoint.parse("http://hello.localhost") do
			it "should be localhost" do
				expect(subject).to be(:localhost?)
			end
		end
		
		describe Async::HTTP::Endpoint.parse("http://localhost.") do
			it "should be localhost" do
				expect(subject).to be(:localhost?)
			end
		end
		
		describe Async::HTTP::Endpoint.parse("http://hello.localhost.") do
			it "should be localhost" do
				expect(subject).to be(:localhost?)
			end
		end
		
		describe Async::HTTP::Endpoint.parse("http://localhost.com") do
			it "should not be localhost" do
				expect(subject).not.to be(:localhost?)
			end
		end
	end
	
	with "#ssl_context" do
		it "does not verify certificates for localhost" do
			endpoint = Async::HTTP::Endpoint.parse("https://localhost")
			
			expect(endpoint.ssl_context.verify_mode).to be == OpenSSL::SSL::VERIFY_NONE
		end
		
		it "verifies certificates for other hosts" do
			endpoint = Async::HTTP::Endpoint.parse("https://example.com")
			
			expect(endpoint.ssl_context.verify_mode).to be == OpenSSL::SSL::VERIFY_PEER
		end
	end
	
	with "#each" do
		let(:endpoint) {Async::HTTP::Endpoint.parse("http://127.0.0.1:8080/index", timeout: 10)}
		
		it "enumerates the resolved endpoints" do
			endpoints = endpoint.each.to_a
			
			expect(endpoints.size).to be == 1
			
			resolved = endpoints.first
			expect(resolved).to be_a(Async::HTTP::Endpoint)
			expect(resolved.url).to be == endpoint.url
			expect(resolved.timeout).to be == 10
			expect(resolved.address.ip_address).to be == "127.0.0.1"
			expect(resolved.address.ip_port).to be == 8080
		end
	end
	
	with "#endpoint=" do
		it "wraps the assigned endpoint for secure connections" do
			endpoint = Async::HTTP::Endpoint.parse("https://localhost")
			tcp_endpoint = ::IO::Endpoint.tcp("127.0.0.1", 8443)
			
			endpoint.endpoint = tcp_endpoint
			
			expect(endpoint.endpoint).to be_a(::IO::Endpoint::SSLEndpoint)
			expect(endpoint.endpoint.endpoint).to be_equal(tcp_endpoint)
		end
		
		it "uses the assigned endpoint for insecure connections" do
			endpoint = Async::HTTP::Endpoint.parse("http://localhost")
			tcp_endpoint = ::IO::Endpoint.tcp("127.0.0.1", 8080)
			
			endpoint.endpoint = tcp_endpoint
			
			expect(endpoint.endpoint).to be_equal(tcp_endpoint)
		end
	end
	
	with "#hash" do
		it "can be used as a hash key" do
			endpoints = {Async::HTTP::Endpoint.parse("http://localhost/") => true}
			
			expect(endpoints[Async::HTTP::Endpoint.parse("http://localhost/")]).to be == true
			expect(endpoints[Async::HTTP::Endpoint.parse("http://localhost/other")]).to be_nil
		end
	end
	
	with "#path" do
		describe Async::HTTP::Endpoint.parse("http://foo.com/bar?baz") do
			it "should have correct path" do
				expect(subject).to have_attributes(path: be == "/bar?baz")
			end
		end
		
		with "websocket scheme" do
			describe Async::HTTP::Endpoint.parse("wss://foo.com/bar?baz") do
				it "should have correct path" do
					expect(subject).to have_attributes(path: be == "/bar?baz")
				end
			end
		end
	end
end

describe Async::HTTP::Endpoint.parse("http://www.google.com/search") do
	it "should select the correct protocol" do
		expect(subject.protocol).to be == Async::HTTP::Protocol::HTTP
	end
	
	it "should parse the correct hostname" do
		expect(subject).to have_attributes(
			scheme: be == "http",
			hostname: be == "www.google.com",
			path: be == "/search"
		)
	end
	
	it "should not be equal if path is different" do
		other = Async::HTTP::Endpoint.parse("http://www.google.com/search?q=ruby")
		expect(subject).not.to be == other
		expect(subject).not.to be(:eql?, other)
	end
end
