# frozen_string_literal: true

module BundleSafeUpdate
  class CLI
    module UpdateOutput
      def update_io
        @update_io || $stdout
      end

      def update_json(result, held_back)
        return nil unless result

        {
          success: result.success,
          updated: result.updated,
          skipped: result.skipped,
          held_back: held_back.map(&:name) - result.exempted.to_a,
          exempted_dependencies: result.exempted.to_a,
          blocked_dependencies: result.blocked_dependencies.map { |dependency| blocked_dependency_json(dependency) }
        }
      end

      def blocked_dependency_json(dependency)
        check = dependency.check_result
        {
          name: check.name, version: check.version, age_days: check.age_days, reason: check.reason,
          needed_by: dependency.needed_by
        }
      end

      def print_exempted(names)
        return if names.empty?

        update_io.puts
        update_io.puts(green("Allowed as dependencies of exempt gems: #{names.join(', ')}"))
      end

      def print_held_back(names)
        return if names.empty?

        update_io.puts
        update_io.puts(green("Held back by the cooldown: #{names.join(', ')}"))
      end

      def print_update_start(gem_names, commands, lock_only: false)
        target = lock_only ? 'lock file for ' : ''
        update_io.puts
        update_io.puts(cyan("Updating #{target}#{gem_names.length} gem(s): #{gem_names.join(', ')}"))
        commands.each { |command| update_io.puts(cyan("Running: #{command.join(' ')}")) }
        update_io.puts(cyan('Then: bundle install')) unless lock_only
      end

      def print_update_result(result, config)
        result.blocked_dependencies.each { |dependency| print_blocked_dependency(dependency, config) }
        update_io.puts(update_status(result))
      end

      def update_status(result)
        return red('Bundle update failed.') unless result.success
        return yellow('No gems updated.') if result.updated.empty?

        green("Bundle updated successfully: #{result.updated.join(', ')}")
      end

      def print_blocked_dependency(dependency, config)
        check = dependency.check_result
        needed_for = dependency.needed_by.empty? ? '' : ", needed to update #{dependency.needed_by.join(', ')}"
        update_io.puts(yellow("BLOCKED: #{check.name} (#{check.version}) - #{blocked_reason(check,
                                                                                            config)}#{needed_for}"))
      end

      def print_skipped(skipped_names)
        names = skipped_names.uniq
        return if names.empty?

        update_io.puts
        update_io.puts(yellow("Skipped #{names.length} blocked gem(s): #{names.join(', ')}"))
      end
    end
  end
end
