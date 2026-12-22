# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2024-2026, by Samuel Williams.

require "async/http/server"
require "async/http/endpoint"
require "sus/fixtures/async"
require "sus/fixtures/async/http"

describe Async::HTTP::Server do
	include Sus::Fixtures::Async::ReactorContext
	
	let(:endpoint) {Async::HTTP::Endpoint.parse("http://localhost:0")}
	let(:app) {Protocol::HTTP::Middleware::Okay}
	let(:server) {subject.new(app, endpoint)}
	
	with "#run" do
		it "runs the server" do
			task = server.run
			
			expect(task).to be_a(Async::Task)
			
			task.stop
		end
	end
	
	with ".for" do
		include Sus::Fixtures::Async::HTTP::ServerContext
		
		def make_server(endpoint)
			Async::HTTP::Server.for(endpoint) do |request|
				Protocol::HTTP::Response[200, {}, ["Hello #{request.path}"]]
			end
		end
		
		it "uses the block as the application" do
			response = client.get("/world")
			
			expect(response.read).to be == "Hello /world"
		end
	end
end
