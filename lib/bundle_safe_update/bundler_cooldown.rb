# frozen_string_literal: true

require 'bundler'
require 'open3'

module BundleSafeUpdate
  BundlerCooldown = Struct.new(:supported, :configured_days, keyword_init: true) do
    def self.detect
      new(supported: lock_supports_cooldown?, configured_days: configured_cooldown_days)
    end

    def self.lock_supports_cooldown?
      output, status = Bundler.with_unbundled_env { Open3.capture2e('bundle', 'lock', '--help') }
      status.success? && output.include?('--cooldown')
    rescue Errno::ENOENT
      false
    end

    def self.configured_cooldown_days
      settings = Bundler.settings
      settings.respond_to?(:cooldown_for) ? settings.cooldown_for : nil
    rescue StandardError
      nil
    end
  end
end
