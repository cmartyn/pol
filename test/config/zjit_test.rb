# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "json"
require "rbconfig"
require "tmpdir"

class ZjitTest < Minitest::Test
  INITIALIZER = File.expand_path("../../config/initializers/zjit.rb", __dir__)

  # Boots an empty Rails app with only this initializer, so Rails' own YJIT
  # default runs in its real order without loading the application.
  PROBE = <<~'RUBY'.freeze
    require "json"
    require "rails"

    RubyVM.send(:remove_const, :ZJIT) if ARGV.fetch(1) == "without_zjit" && defined?(RubyVM::ZJIT)

    class Probe < Rails::Application
      config.load_defaults 8.1
      config.root = ARGV.fetch(2)
      config.eager_load = false
      config.logger = Logger.new(IO::NULL)
      config.secret_key_base = "probe"
      config.paths.add "config/initializers", with: ARGV.fetch(0)
    end
    Probe.initialize!

    puts JSON.generate(
      yjit: RubyVM::YJIT.enabled?,
      zjit: defined?(RubyVM::ZJIT.enabled?) ? RubyVM::ZJIT.enabled? : false
    )
  RUBY

  def test_production_runs_zjit_instead_of_yjit
    skip "this Ruby was built without ZJIT" unless defined?(RubyVM::ZJIT.enable)

    assert_equal({ "yjit" => false, "zjit" => true }, probe("production"))
  end

  def test_production_keeps_yjit_on_a_ruby_built_without_zjit
    skip "this Ruby was built without YJIT" unless defined?(RubyVM::YJIT.enable)

    assert_equal({ "yjit" => true, "zjit" => false }, probe("production", "without_zjit"))
  end

  def test_other_environments_run_no_jit
    skip "this Ruby was built without YJIT" unless defined?(RubyVM::YJIT.enable)

    assert_equal({ "yjit" => false, "zjit" => false }, probe("test"))
  end

  private

  def probe(environment, build = "as_built")
    # An empty root, so the probe doesn't load this app's config/environments.
    Dir.mktmpdir do |root|
      output, errors, status = Open3.capture3(
        { "RAILS_ENV" => environment, "RACK_ENV" => environment, "RUBYOPT" => nil },
        RbConfig.ruby, "-rbundler/setup", "-e", PROBE, INITIALIZER, build, root
      )
      assert status.success?, errors
      JSON.parse(output.lines.last)
    end
  end
end
