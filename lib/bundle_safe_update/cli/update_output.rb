# frozen_string_literal: true

module BundleSafeUpdate
  class CLI
    module UpdateOutput
      def print_update_start(gem_names, commands, lock_only: false)
        target = lock_only ? 'lock file for ' : ''
        puts
        puts(cyan("Updating #{target}#{gem_names.length} gem(s): #{gem_names.join(', ')}"))
        commands.each { |command| puts(cyan("Running: #{command.join(' ')}")) }
        puts(cyan('Then: bundle install')) unless lock_only
      end

      def print_update_result(result, config)
        result.blocked_dependencies.each { |dependency| print_blocked_dependency(dependency, config) }
        if !result.success
          puts(red('Bundle update failed.'))
        elsif result.updated.empty?
          puts(yellow('No gems updated.'))
        else
          puts(green("Bundle updated successfully: #{result.updated.join(', ')}"))
        end
      end

      def print_blocked_dependency(dependency, config)
        check = dependency.check_result
        needed_for = dependency.needed_by.empty? ? '' : ", needed to update #{dependency.needed_by.join(', ')}"
        puts(yellow("BLOCKED: #{check.name} (#{check.version}) - #{blocked_reason(check, config)}#{needed_for}"))
      end

      def print_skipped(skipped_names)
        names = skipped_names.uniq
        return if names.empty?

        puts
        puts(yellow("Skipped #{names.length} blocked gem(s): #{names.join(', ')}"))
      end
    end
  end
end
