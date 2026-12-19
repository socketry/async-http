# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2018-2024, by Samuel Williams.
# Copyright, 2019-2020, by Brian Morearty.

require "async/http/middleware/location_redirector"
require "async/http/server"

require "sus/fixtures/async/http"

describe Async::HTTP::Middleware::LocationRedirector do
	include Sus::Fixtures::Async::HTTP::ServerContext
	
	let(:relative_location) {subject.new(@client, 1)}
	
	with "server redirections" do
		with "301" do
			let(:app) do
				Protocol::HTTP::Middleware.for do |request|
					case request.path
					when "/home"
						Protocol::HTTP::Response[301, {"location" => "/"}, []]
					when "/"
						Protocol::HTTP::Response[301, {"location" => "/index.html"}, []]
					when "/index.html"
						Protocol::HTTP::Response[200, {}, [request.method]]
					end
				end
			end
			
			it "should redirect POST to GET" do
				body = Protocol::HTTP::Body::Buffered.wrap(["Hello, World!"])
				expect(body).to receive(:finish)
				
				response = relative_location.post("/", {}, body)
				
				expect(response).to be(:success?)
				expect(response.read).to be == "GET"
			end
			
			with "limiting redirects" do
				it "should allow the maximum number of redirects" do
					response = relative_location.get("/")
					response.finish
					expect(response).to be(:success?)
				end
				
				it "should fail with maximum redirects" do
					expect do
						response = relative_location.get("/home")
					end.to raise_exception(subject::TooManyRedirects, message: be =~ /maximum/)
				end
			end
			
			with "handle_redirect returning false" do
				before do
					expect(relative_location).to receive(:handle_redirect).and_return(false)
				end
				
				it "should not follow the redirect" do
					response = relative_location.get("/")
					response.finish
					
					expect(response).to be(:redirection?)
				end
			end
		end
		
		with "302" do
			let(:app) do
				Protocol::HTTP::Middleware.for do |request|
					case request.path
					when "/"
						Protocol::HTTP::Response[302, {"location" => "/index.html"}, []]
					when "/index.html"
						Protocol::HTTP::Response[200, {}, [request.method]]
					end
				end
			end
			
			it "should redirect POST to GET" do
				response = relative_location.post("/")
				
				expect(response).to be(:success?)
				expect(response.read).to be == "GET"
			end
		end
		
		with "307" do
			let(:app) do
				Protocol::HTTP::Middleware.for do |request|
					case request.path
					when "/"
						Protocol::HTTP::Response[307, {"location" => "/index.html"}, []]
					when "/index.html"
						Protocol::HTTP::Response[200, {}, [request.method]]
					end
				end
			end
			
			it "should redirect with same method" do
				response = relative_location.post("/")
				
				expect(response).to be(:success?)
				expect(response.read).to be == "POST"
			end
		end
		
		with "308" do
			let(:app) do
				Protocol::HTTP::Middleware.for do |request|
					case request.path
					when "/"
						Protocol::HTTP::Response[308, {"location" => "/index.html"}, []]
					when "/index.html"
						Protocol::HTTP::Response[200, {}, [request.method]]
					end
				end
			end
			
			it "should redirect with same method" do
				response = relative_location.post("/")
				
				expect(response).to be(:success?)
				expect(response.read).to be == "POST"
			end
		end
	end
	
	with "other redirections" do
		let(:app) do
			Protocol::HTTP::Middleware.for do |request|
				case request.path
				when "/absolute"
					Protocol::HTTP::Response[302, {"location" => "https://example.com/index.html"}, []]
				when "/missing"
					Protocol::HTTP::Response[302, {}, ["No location"]]
				end
			end
		end
		
		it "does not follow absolute locations" do
			response = relative_location.get("/absolute")
			
			expect(response.status).to be == 302
			expect(response.headers["location"]).to be == "https://example.com/index.html"
		ensure
			response&.close
		end
		
		it "returns redirections without a location" do
			response = relative_location.get("/missing")
			
			expect(response.status).to be == 302
			expect(response.read).to be == "No location"
		end
	end
	
	with "#redirect_with_get?" do
		def redirect_with_get?(method, status)
			relative_location.redirect_with_get?(Protocol::HTTP::Request[method, "/"], Protocol::HTTP::Response[status])
		end
		
		it "switches to GET for 301 and 302 redirects" do
			expect(redirect_with_get?("POST", 301)).to be == true
			expect(redirect_with_get?("POST", 302)).to be == true
		end
		
		it "preserves the method for 307 and 308 redirects" do
			expect(redirect_with_get?("POST", 307)).to be == false
			expect(redirect_with_get?("POST", 308)).to be == false
		end
		
		it "does not switch GET requests" do
			expect(redirect_with_get?("GET", 301)).to be_falsey
		end
	end
end
