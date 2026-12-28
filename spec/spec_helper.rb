# frozen_string_literal: true

require "caustics"

# Commands and compilers run in their own processes, so threads that wait for them use all cores.
module AtOnce
  def at_once(items, &block) = items.map { |item| Thread.new(item, &block) }.map(&:value)
end

RSpec.configure do |config|
  config.include AtOnce

  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end
end
