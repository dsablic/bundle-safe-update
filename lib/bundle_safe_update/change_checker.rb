# frozen_string_literal: true

module BundleSafeUpdate
  class ChangeChecker
    def initialize(config:, lockfile_path:, risk_cache: nil, gem_checker: nil, risk_checker: nil)
      lockfile_parser = LockfileParser.new(lockfile_path:)
      @gem_checker = gem_checker || GemChecker.new(config:, max_threads: config.max_threads, lockfile_parser:)
      @risk_checker = risk_checker || (risk_cache && RiskChecker.new(config:, lockfile_parser:, cache: risk_cache))
    end

    def check_all(changed_gems)
      results = @gem_checker.check_all(changed_gems)
      return results unless @risk_checker

      risk_blocked = risk_blocked_by_name(results.select { |result| risk_checked?(result) })
      results.map { |result| risk_blocked.key?(result.name) ? risk_result(result, risk_blocked[result.name]) : result }
    end

    private

    def risk_checked?(result)
      result.allowed || result.reason == 'too new'
    end

    def risk_blocked_by_name(candidates)
      @risk_checker.check_all(candidates).select(&:blocked).to_h { |risk| [risk.gem_name, risk] }
    end

    def risk_result(result, risk)
      messages = risk.signals.select { |signal| signal.mode == 'block' }.map(&:message)
      result.dup.tap do |blocked|
        blocked.allowed = false
        blocked.reason = "risk signal: #{messages.join(', ')}"
      end
    end
  end
end
