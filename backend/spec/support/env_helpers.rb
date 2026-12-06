# frozen_string_literal: true

# Temporarily set/unset ENV keys for the duration of a block, restoring originals afterwards.
module EnvHelpers
  def with_env(overrides)
    original = nil
    original = overrides.keys.index_with { |key| ENV[key] }
    overrides.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    yield
  ensure
    original&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end
end
