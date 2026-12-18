# frozen_string_literal: true

module BundleSafeUpdate
  class CLI
    module Updating
      AGE_CHECKED_REASONS = ['satisfies minimum age', 'too new'].freeze

      def split_blocked(blocked, update_result)
        handled = update_result&.cooled.to_a + update_result&.exempted.to_a
        blocked.partition { |result| result.reason != 'too new' || !handled.include?(result.name) }
      end

      def build_updater(config, options)
        baseline = options[:risk] == false ? nil : owner_baseline
        SafeUpdater.new(
          config:,
          runner: SafeUpdater.command_runner(out: options[:json] ? :err : :out),
          checker_factory: ->(lockfile_path) { ChangeChecker.new(config:, lockfile_path:, risk_cache: baseline&.copy) }
        )
      end

      def perform_update(allowed, blocked, risk_results, config, options)
        @update_io = options[:json] ? $stderr : $stdout
        updater = build_updater(config, options)
        risk_blocked_names = risk_results.select(&:blocked).map(&:gem_name)
        updatable = update_candidates(allowed, blocked, updater).reject { |r| risk_blocked_names.include?(r.name) }
        return if updatable.empty?

        update_result = run_safe_update(updater, updatable, config)
        print_not_updated(blocked, risk_blocked_names, update_result)
        update_result
      end

      def print_not_updated(blocked, risk_blocked_names, update_result)
        outstanding, handled = split_blocked(blocked, update_result)
        print_held_back(handled.map(&:name) - update_result.exempted.to_a)
        print_exempted(update_result.exempted.to_a)
        print_skipped(outstanding.map(&:name) + risk_blocked_names + update_result.skipped - update_result.updated)
      end

      def update_candidates(allowed, blocked, updater)
        return allowed unless updater.resolver_cooldown?

        allowed + blocked.select { |result| result.reason == 'too new' }
      end

      def run_safe_update(updater, updatable, config)
        gem_names = updatable.map(&:name)
        exempt = updatable.reject { |result| AGE_CHECKED_REASONS.include?(result.reason) }.map(&:name)
        optional = updatable.select { |result| result.reason == 'too new' }.map(&:name)
        print_update_start(gem_names, updater.lock_commands(gem_names, exempt:), lock_only: config.lock_only)
        result = updater.update(gem_names, lock_only: config.lock_only, exempt:, optional:)
        print_update_result(result, config)
        result
      end
    end
  end
end
