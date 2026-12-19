# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2018-2024, by Samuel Williams.

require "async/http/statistics"
require "sus/fixtures/async/http"
require "async/promise"

describe Async::HTTP::Statistics do
	include Sus::Fixtures::Async::HTTP::ServerContext
	
	let(:app) do
		Protocol::HTTP::Middleware.for do |request|
			statistics = subject.start
			
			response = Protocol::HTTP::Response[200, {}, ["Hello ", "World!"]]
			
			statistics.wrap(response) do |statistics, error|
				expect(statistics.sent).to be == 12
				expect(error).to be_nil
			end.tap do |response|
				expect(response.body).to receive(:complete_statistics)
			end
		end
	end
	
	it "client can get resource" do
		response = client.get("/")
		expect(response.read).to be == "Hello World!"
		
		expect(response).to be(:success?)
	end
	
	with "completed statistics" do
		let(:completed) {Async::Promise.new}
		
		let(:app) do
			completed = self.completed
			
			Protocol::HTTP::Middleware.for do |request|
				response = Protocol::HTTP::Response[200, {}, ["Hello ", "World!"]]
				
				Async::HTTP::Statistics.start.wrap(response) do |statistics, error|
					completed.resolve(statistics)
				end
			end
		end
		
		it "records the timing of the response body" do
			response = client.get("/")
			expect(response.read).to be == "Hello World!"
			
			statistics = completed.wait
			
			expect(statistics.sent).to be == 12
			expect(statistics.first_chunk_duration).to be <= statistics.total_duration
			expect(statistics.to_s).to be =~ /\Asent 12 bytes; took [\d.]+ms in total; took [\d.]+ms until first chunk\z/
			expect(statistics.inspect).to be(:include?, statistics.to_s)
		end
	end
	
	with Async::HTTP::Body::Statistics do
		let(:body) {Protocol::HTTP::Body::Buffered.wrap("Hello World!")}
		
		it "has no durations until the body is used" do
			statistics = Async::HTTP::Body::Statistics.new(Async::Clock.now, body, nil)
			
			expect(statistics.total_duration).to be_nil
			expect(statistics.first_chunk_duration).to be_nil
			expect(statistics.to_s).to be == "sent 0 bytes"
		end
		
		it "formats long durations in seconds" do
			statistics = Async::HTTP::Body::Statistics.new(Async::Clock.now - 2.0, body, nil)
			
			statistics.read
			statistics.close
			
			expect(statistics.total_duration).to be >= 2.0
			expect(statistics.to_s).to be =~ /\Asent 12 bytes; took \d+\.\ds in total; took \d+\.\ds until first chunk\z/
		end
	end
end
