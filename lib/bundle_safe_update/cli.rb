# frozen_string_literal: true

require 'bundler'
require 'optparse'
require 'json'
require_relative 'cli/options'
require_relative 'cli/output'
require_relative 'cli/update_output'

module BundleSafeUpdate
  class CLI
    include ColorOutput
    include Options
    include Output
    include UpdateOutput

    EXIT_SUCCESS = 0
    EXIT_VIOLATIONS = 1
    EXIT_ERROR = 2

    AGE_CHECKED_REASONS = ['satisfies minimum age', 'too new'].freeze

    def self.run(args)
      new.run(args)
    end

    def run(args)
      options, gems = parse_options(args)
      config = Config.new(options)
      return dry_run(config) if options[:dry_run]

      results = check_gems(config, options[:verbose], gems)
      process_results(results, config, options)
    rescue StandardError => e
      handle_error(e, options[:verbose])
      EXIT_ERROR
    end

    private

    def parse_options(args)
      options = {}
      build_option_parser(options).parse!(args)
      [options, args]
    end

    def dry_run(config)
      dry_run_output(config)
      EXIT_SUCCESS
    end

    def check_gems(config, verbose, gems = [])
      puts(cyan('Checking gem versions...')) if verbose
      outdated_gems = OutdatedChecker
                      .new(gems:)
                      .outdated_gems
      return log_empty_result(verbose) if outdated_gems.empty?

      puts(cyan("Found #{outdated_gems.length} outdated gem(s)")) if verbose
      GemChecker
        .new(config:, max_threads: config.max_threads)
        .check_all(outdated_gems)
    end

    def log_empty_result(verbose)
      puts(green('No outdated gems found.')) if verbose
      []
    end

    def process_results(results, config, options)
      allowed, blocked = partition_results(results)
      output_human(results, blocked, config) unless options[:json]
      risk_results = run_risk_check(results, config, options)
      update_result = perform_update(allowed, blocked, risk_results, config, options) if config.update && results.any?
      outstanding, held_back = split_blocked(blocked, update_result)
      audit_result = run_audit(config, options)
      output_json(results, config, outstanding, update_json(update_result, held_back)) if options[:json]
      determine_exit_code(config, outstanding, risk_results, update_result, audit_result)
    end

    def split_blocked(blocked, update_result)
      blocked.partition do |result|
        result.reason != 'too new' || !update_result&.cooled.to_a.include?(result.name)
      end
    end

    def run_risk_check(results, config, options)
      return [] if options[:risk] == false

      risk_checker = RiskChecker.new(config: config)
      risk_results = options[:refresh_cache] ? [] : risk_checker.check_all(results)
      output_risk_results(risk_results, options) unless options[:json]
      risk_checker.save_cache
      risk_results
    end

    def partition_results(results)
      [results.select(&:allowed), results.reject(&:allowed)]
    end

    def determine_exit_code(config, blocked, risk_results, update_result, audit_result)
      return EXIT_ERROR if update_result&.success == false
      return EXIT_SUCCESS if config.warn_only
      return EXIT_SUCCESS unless violations?(blocked, risk_results, update_result, audit_result)

      EXIT_VIOLATIONS
    end

    def violations?(blocked, risk_results, update_result, audit_result)
      blocked.any? || risk_results.any?(&:blocked) || update_blocked?(update_result) || vulnerable?(audit_result)
    end

    def update_blocked?(update_result)
      update_result&.blocked_dependencies&.any?
    end

    def vulnerable?(audit_result)
      audit_result&.vulnerabilities&.any?
    end

    def run_audit(config, options)
      return nil unless config.audit

      audit_result = AuditChecker.new.check
      output_audit_result(audit_result) unless options[:json]
      audit_result
    end

    def perform_update(allowed, blocked, risk_results, config, options)
      @update_io = options[:json] ? $stderr : $stdout
      updater = SafeUpdater.new(config:, runner: SafeUpdater.command_runner(out: options[:json] ? :err : :out))
      risk_blocked_names = risk_results.select(&:blocked).map(&:gem_name)
      updatable = update_candidates(allowed, blocked, updater).reject { |r| risk_blocked_names.include?(r.name) }
      return if updatable.empty?

      update_result = run_safe_update(updater, updatable, config)
      print_not_updated(blocked, risk_blocked_names, update_result)
      update_result
    end

    def print_not_updated(blocked, risk_blocked_names, update_result)
      outstanding, held_back = split_blocked(blocked, update_result)
      print_held_back(held_back.map(&:name))
      print_skipped(outstanding.map(&:name) + risk_blocked_names + update_result.skipped - update_result.updated)
    end

    def update_candidates(allowed, blocked, updater)
      return allowed unless updater.resolver_cooldown?

      allowed + blocked.select { |result| result.reason == 'too new' }
    end

    def run_safe_update(updater, updatable, config)
      gem_names = updatable.map(&:name)
      exempt = updatable.reject { |result| AGE_CHECKED_REASONS.include?(result.reason) }.map(&:name)
      print_update_start(gem_names, updater.lock_commands(gem_names, exempt:), lock_only: config.lock_only)
      result = updater.update(gem_names, lock_only: config.lock_only, exempt:)
      print_update_result(result, config)
      result
    end

    def handle_error(error, verbose)
      warn(red("Error: #{error.message}"))
      warn(error.backtrace.join("\n")) if verbose
    end
  end
end
