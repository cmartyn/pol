# Run production on ZJIT, the newer of Ruby 4.1's two compilers, in place of
# the YJIT that Rails turns on by default. Ruby allows only one at a time.
#
# A Ruby built without ZJIT has no RubyVM::ZJIT at all, so there the check
# fails and Rails' YJIT default stands.
if Rails.env.production? && defined?(RubyVM::ZJIT.enable)
  Rails.application.config.yjit = false
  # Waiting until boot is done keeps ZJIT from compiling code that only boot runs.
  Rails.application.config.after_initialize { RubyVM::ZJIT.enable }
end
