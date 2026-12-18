# frozen_string_literal: true

module BundleSafeUpdate
  class CLI
    module UpdateOutput
      def print_update_start(gem_names, lock_only: false)
        names = gem_names.join(' ')
        puts
        if lock_only
          puts(cyan("Updating lock file for #{gem_names.length} gem(s): #{gem_names.join(', ')}"))
          puts(cyan("Running: bundle lock --conservative --update #{names}"))
        else
          puts(cyan("Updating #{gem_names.length} gem(s): #{gem_names.join(', ')}"))
          puts(cyan("Running: bundle lock --conservative --update #{names}, then bundle install"))
        end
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
