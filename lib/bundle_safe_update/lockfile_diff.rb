# frozen_string_literal: true

require 'bundler'

module BundleSafeUpdate
  class LockfileDiff
    def initialize(old_content, new_content)
      @old_lockfile_specs = all_specs(parse(old_content))
      @new_lockfile_specs = all_specs(parse(new_content))
      @old_specs = rubygems_specs(@old_lockfile_specs)
      @new_specs = rubygems_specs(@new_lockfile_specs)
      @old_versions = versions(@old_lockfile_specs)
      @new_versions = versions(@new_lockfile_specs)
      @dependencies = dependency_graph(@new_lockfile_specs)
    end

    def changed_gems
      added_specs.map do |name, version, platform|
        OutdatedChecker::OutdatedGem.new(
          name:,
          current_version: @old_versions[name]&.to_s,
          newest_version: version,
          platform:
        )
      end
    end

    def changed_names
      added_specs.map(&:first).uniq
    end

    def downgraded_names
      @new_versions.select { |name, version| @old_versions[name] && version < @old_versions[name] }.keys
    end

    def responsible_for(gem_names, candidates)
      traced = forced_by_candidates(gem_names, candidates)
      return traced if traced.any?

      reachable_candidates(gem_names, candidates)
    end

    def forced_by_candidates(gem_names, candidates)
      candidates & traced_causes(gem_names)
    end

    private

    def traced_causes(gem_names)
      seen = Set.new
      pending = gem_names.dup
      until pending.empty?
        name = pending.pop
        pending.concat(forced_by(name)) if seen.add?(name)
      end
      seen.to_a
    end

    def forced_by(name)
      required_by_new_specs(name) + outgrown_dependencies(name)
    end

    def required_by_new_specs(name)
      old_version = @old_versions[name]
      @new_lockfile_specs.select do |spec|
        dependency = dependency_on(spec, name)
        dependency && (old_version.nil? || !dependency.requirement.satisfied_by?(old_version))
      end.map(&:name)
    end

    def outgrown_dependencies(name)
      old_spec = @old_lockfile_specs.find { |spec| spec.name == name }
      return [] unless old_spec

      old_spec.dependencies.filter_map do |dependency|
        new_version = @new_versions[dependency.name]
        dependency.name if new_version && !dependency.requirement.satisfied_by?(new_version)
      end
    end

    def dependency_on(spec, name)
      spec.dependencies.find { |dependency| dependency.name == name }
    end

    def reachable_candidates(gem_names, candidates)
      direct = candidates.select { |candidate| reaches?(candidate, gem_names) }
      return direct if direct.any?

      parents = changed_names.reject { |name| gem_names.include?(name) }.select { |name| reaches?(name, gem_names) }
      candidates.select do |candidate|
        parents.any? { |parent| reachable_from(parent, avoiding: gem_names).include?(candidate) }
      end
    end

    def added_specs
      @new_specs - @old_specs
    end

    def parse(content)
      return nil if content.nil? || content.empty?

      Bundler::LockfileParser.new(content)
    end

    def all_specs(lockfile)
      lockfile ? lockfile.specs : []
    end

    def rubygems_specs(specs)
      specs.select { |spec| spec.source.is_a?(Bundler::Source::Rubygems) }
           .map { |spec| [spec.name, spec.version.to_s, spec.platform.to_s] }
    end

    def versions(specs)
      specs.to_h { |spec| [spec.name, spec.version] }
    end

    def dependency_graph(specs)
      specs.each_with_object(Hash.new { |h, k| h[k] = Set.new }) do |spec, graph|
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
