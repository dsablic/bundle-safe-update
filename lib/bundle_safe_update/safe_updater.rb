# frozen_string_literal: true

require 'bundler'
require 'fileutils'

module BundleSafeUpdate
  class SafeUpdater
    Result = Struct.new(:success, :updated, :skipped, :blocked_dependencies, :cooled, keyword_init: true)
    BlockedDependency = Struct.new(:check_result, :needed_by, keyword_init: true)

    class LockfileMissing < StandardError; end

    LOCK_COMMAND = %w[bundle lock --conservative --update].freeze
    INSTALL_COMMAND = %w[bundle install].freeze
    INSTALL_ENV = { 'BUNDLE_FROZEN' => 'true' }.freeze

    def self.default_lockfile_path
      Bundler.with_unbundled_env { Bundler::SharedHelpers.default_lockfile.to_s }
    end

    def self.command_runner(out: :out)
      ->(command, env = {}) { Bundler.with_unbundled_env { system(env, *command, out:) } }
    end

    def initialize(config:, lockfile_path: nil, runner: nil, checker_factory: nil, bundler_cooldown: nil)
      @cooldown_days = config.cooldown_days
      @bundler_cooldown = bundler_cooldown
      @lockfile_path = lockfile_path || self.class.default_lockfile_path
      @runner = runner || self.class.command_runner
      @checker_factory = checker_factory || default_checker_factory(config)
    end

    def resolver_cooldown?
      bundler_cooldown.supported
    end

    def lock_commands(gem_names, exempt: [])
      return [LOCK_COMMAND + gem_names] unless resolver_cooldown?

      configured = bundler_cooldown.configured_days
      passes = [[gem_names & exempt, configured || 0], [gem_names - exempt, [@cooldown_days, configured].compact.max]]
      passes.reject { |names, _days| names.empty? }.map do |names, days|
        LOCK_COMMAND + names + ['--cooldown', days.to_s]
      end
    end

    def update(gem_names, lock_only:, exempt: [], optional: [])
      @exempt = exempt
      @optional = optional
      original = read_lockfile
      keep_original_unless_successful(original) { attempt(original, gem_names, lock_only) }
    end

    private

    def bundler_cooldown
      @bundler_cooldown ||= BundlerCooldown.detect
    end

    def default_checker_factory(config)
      lambda {
        GemChecker.new(
          config:,
          max_threads: config.max_threads,
          lockfile_parser: LockfileParser.new(lockfile_path: @lockfile_path)
        )
      }
    end

    def keep_original_unless_successful(original)
      result = nil
      result = yield
    ensure
      restore(original) unless result&.success
    end

    def attempt(original, gem_names, lock_only)
      blocked = {}
      remaining = resolve(original, gem_names, blocked)
      return failure(blocked) unless remaining
      return failure(blocked) unless remaining.empty? || lock_only || install

      changed = LockfileDiff.new(original, read_lockfile).changed_names
      Result.new(success: true, updated: remaining & changed, skipped: gem_names - remaining,
                 blocked_dependencies: blocked.values, cooled: cooled(remaining))
    end

    def resolve(original, remaining, blocked)
      return remaining if remaining.empty?

      resolved = lock(remaining)
      return retry_without(original, remaining, remaining & @optional, blocked) unless resolved

      diff, too_new = check_changes(original, resolved)
      downgraded = diff.downgraded_names & remaining
      return retry_without(original, remaining, downgraded, blocked) if downgraded.any?
      return remaining if too_new.empty?

      retry_without(original, remaining, exclude(diff, too_new, remaining, blocked), blocked)
    end

    def retry_without(original, remaining, dropped, blocked)
      return nil if dropped.empty?

      restore(original)
      resolve(original, remaining - dropped, blocked)
    end

    def lock(gem_names)
      return nil unless lock_commands(gem_names, exempt: @exempt).all? { |command| @runner.call(command) }

      read_lockfile || raise(LockfileMissing, "bundle lock did not write #{@lockfile_path}")
    end

    def install
      @runner.call(INSTALL_COMMAND, INSTALL_ENV)
    end

    def check_changes(original, resolved)
      diff = LockfileDiff.new(original, resolved)
      too_new = @checker_factory.call.check_all(diff.changed_gems).reject(&:allowed).uniq(&:name)
      [diff, too_new]
    end

    def exclude(diff, too_new, remaining, blocked)
      too_new.each { |result| record_blocked(blocked, result, diff.responsible_for([result.name], remaining)) }
      excluded = diff.responsible_for(too_new.map(&:name), remaining)
      excluded.empty? ? remaining : excluded
    end

    def record_blocked(blocked, result, needed_by)
      if blocked.key?(result.name)
        blocked[result.name].needed_by |= needed_by
      else
        blocked[result.name] = BlockedDependency.new(check_result: result, needed_by:)
      end
    end

    def cooled(gem_names)
      resolver_cooldown? ? gem_names - @exempt : []
    end

    def failure(blocked)
      Result.new(success: false, updated: [], skipped: [], blocked_dependencies: blocked.values, cooled: [])
    end

    def read_lockfile
      File.exist?(@lockfile_path) ? File.read(@lockfile_path) : nil
    end

    def restore(content)
      if content
        File.write(@lockfile_path, content)
      else
        FileUtils.rm_f(@lockfile_path)
      end
    end
  end
end
