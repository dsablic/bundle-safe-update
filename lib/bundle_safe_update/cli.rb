# frozen_string_literal: true

require 'bundler'
require 'optparse'
require 'json'
require_relative 'cli/options'
require_relative 'cli/output'
require_relative 'cli/update_output'
require_relative 'cli/updating'

module BundleSafeUpdate
  class CLI
    include ColorOutput
    include Options
    include Output
    include UpdateOutput
    include Updating

    EXIT_SUCCESS = 0
    EXIT_VIOLATIONS = 1
    EXIT_ERROR = 2

    def self.run(args)
      new.run(args)
    end

    def run(args)
      options, gems = parse_options(args)
      config = @config = Config.new(options)
      return dry_run(config) if options[:dry_run]

      @verbose_io = options[:json] ? $stderr : $stdout
      results = check_gems(config, gems)
      process_results(results, config, options)
    rescue StandardError => e
      handle_error(e, options || {})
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

    def check_gems(config, gems = [])
      verbose = config.verbose
      @verbose_io.puts(cyan('Checking gem versions...')) if verbose
      outdated_gems = OutdatedChecker
                      .new(gems:)
                      .outdated_gems
      return log_empty_result(verbose) if outdated_gems.empty?

      @verbose_io.puts(cyan("Found #{outdated_gems.length} outdated gem(s)")) if verbose
      GemChecker
        .new(config:, max_threads: config.max_threads)
        .check_all(outdated_gems)
    end

    def log_empty_result(verbose)
      @verbose_io.puts(green('No outdated gems found.')) if verbose
      []
    end

    def process_results(results, config, options)
      allowed, blocked = partition_results(results)
      report_checks(results, blocked, config, options)
      risk_results = run_risk_check(results, config, options)
      update_result = perform_update(allowed, blocked, risk_results, config, options) if config.update && results.any?
      outstanding, held_back = split_blocked(blocked, update_result)
      audit_result = run_audit(config, options)
      report_update(results, config, options, outstanding, update_json(update_result, held_back))
      determine_exit_code(config, outstanding, risk_results, update_result, audit_result)
    end

    def report_update(results, config, options, outstanding, update)
      output_json(results, config, outstanding, update) if options[:json] && config.update
    end

    def report_checks(results, blocked, config, options)
      if !options[:json]
        output_human(results, blocked, config)
      elsif !config.update
        output_json(results, config, blocked)
      end
    end

    def run_risk_check(results, config, options)
      return [] if options[:risk] == false

      risk_checker = RiskChecker.new(config:, cache: owner_baseline.copy)
      risk_results = options[:refresh_cache] ? [] : risk_checker.check_all(results)
      output_risk_results(risk_results, options) unless options[:json]
      risk_checker.save_cache
      risk_results
    end

    def owner_baseline
      @owner_baseline ||= RiskCache.new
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

    def handle_error(error, options)
      warn(red("Error: #{error.message}"))
      warn(error.backtrace.join("\n")) if options[:verbose] || @config&.verbose
      puts(JSON.pretty_generate(ok: false, error: error.message)) if options[:json] && !@json_written
    end
  end
end
