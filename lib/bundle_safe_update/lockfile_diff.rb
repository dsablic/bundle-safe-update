# frozen_string_literal: true

require 'bundler'

module BundleSafeUpdate
  class LockfileDiff
    def initialize(old_content, new_content)
      new_lockfile = parse(new_content)
      @old_specs = rubygems_specs(parse(old_content))
      @new_specs = rubygems_specs(new_lockfile)
      @old_versions = @old_specs.to_h { |name, version, _platform| [name, version] }
      @dependencies = dependency_graph(new_lockfile)
    end

    def changed_gems
      added_specs.map do |name, version, platform|
        OutdatedChecker::OutdatedGem.new(
          name:,
          current_version: @old_versions[name],
          newest_version: version,
          platform:
        )
      end
    end

    def responsible_for(gem_names, candidates)
      direct = candidates.select { |candidate| reaches?(candidate, gem_names) }
      return direct if direct.any?

      parents = changed_names.reject { |name| gem_names.include?(name) }.select { |name| reaches?(name, gem_names) }
      candidates.select do |candidate|
        parents.any? { |parent| reachable_from(parent, avoiding: gem_names).include?(candidate) }
      end
    end

    private

    def added_specs
      @new_specs - @old_specs
    end

    def changed_names
      added_specs.map(&:first).uniq
    end

    def parse(content)
      return nil if content.nil? || content.empty?

      Bundler::LockfileParser.new(content)
    end

    def rubygems_specs(lockfile)
      return [] unless lockfile

      lockfile.specs
              .select { |spec| spec.source.is_a?(Bundler::Source::Rubygems) }
              .map { |spec| [spec.name, spec.version.to_s, spec.platform.to_s] }
    end

    def dependency_graph(lockfile)
      return {} unless lockfile

      lockfile.specs.each_with_object(Hash.new { |h, k| h[k] = Set.new }) do |spec, graph|
        graph[spec.name].merge(spec.dependencies.map(&:name))
      end
    end

    def reaches?(name, gem_names)
      reachable_from(name).intersect?(gem_names)
    end

    def reachable_from(name, avoiding: [])
      seen = Set.new
      pending = [name]
      until pending.empty?
        current = pending.pop
        next if avoiding.include?(current) || !seen.add?(current)

        pending.concat(@dependencies.fetch(current, []).to_a)
      end
      seen
    end
  end
end
