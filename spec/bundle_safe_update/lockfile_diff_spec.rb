# frozen_string_literal: true

RSpec.describe BundleSafeUpdate::LockfileDiff do
  def lockfile(gem_specs, path_specs: '')
    <<~LOCK
      PATH
        remote: .
        specs:
      #{path_specs}
      GEM
        remote: https://rubygems.org/
        specs:
      #{gem_specs}
      PLATFORMS
        ruby

      DEPENDENCIES
        rubocop

      BUNDLED WITH
        4.1.2
    LOCK
  end

  let(:old_content) do
    lockfile(<<~SPECS.gsub(/^/, '    '))
      ast (2.4.3)
      parallel (1.28.0)
      prism (1.6.0)
      rubocop (1.81.7)
        parallel (~> 1.10)
        prism (>= 1.4)
        rubocop-ast (>= 1.47)
      rubocop-ast (1.48.0)
        ast (~> 2.4)
        prism (>= 1.4)
      rake (13.3.1)
    SPECS
  end

  let(:new_content) do
    lockfile(<<~SPECS.gsub(/^/, '    '))
      ast (2.4.3)
      parallel (2.3.0)
      prism (2.3.0)
      prism (2.3.0-arm64-darwin)
      rbs (4.3.0)
      rubocop (1.93.0)
        parallel (>= 1.10)
        rubocop-ast (>= 1.54)
      rubocop-ast (1.54.0)
        ast (~> 2.4)
        prism (>= 1.7)
      rake (13.4.2)
      rdoc (8.1.0)
        rbs (>= 4.0.0)
    SPECS
  end

  let(:diff) { described_class.new(old_content, new_content) }

  describe '#changed_gems' do
    it 'lists every gem whose version changed or was added' do
      expect(diff.changed_gems.map(&:name).uniq)
        .to contain_exactly('parallel', 'prism', 'rbs', 'rubocop', 'rubocop-ast', 'rake', 'rdoc')
    end

    it 'records the old and new versions' do
      prism = diff.changed_gems.find { |g| g.name == 'prism' }
      expect([prism.current_version, prism.newest_version]).to eq(['1.6.0', '2.3.0'])
    end

    it 'has no current version for newly added gems' do
      rbs = diff.changed_gems.find { |g| g.name == 'rbs' }
      expect(rbs.current_version).to be_nil
    end

    it 'ignores gems that are not from a rubygems source' do
      old_with_path = lockfile('    rake (13.3.1)', path_specs: '    mygem (1.0.0)')
      new_with_path = lockfile('    rake (13.4.2)', path_specs: '    mygem (1.0.1)')
      expect(described_class.new(old_with_path, new_with_path).changed_gems.map(&:name)).to eq(['rake'])
    end

    it 'lists each changed platform build separately' do
      prism = diff.changed_gems.select { |g| g.name == 'prism' }
      expect(prism.map(&:platform)).to contain_exactly('ruby', 'arm64-darwin')
    end

    it 'lists a new platform build of an unchanged version' do
      old_lock = lockfile('    rake (13.3.1)')
      new_lock = lockfile("    rake (13.3.1)\n    rake (13.3.1-x86_64-linux)")
      expect(described_class.new(old_lock, new_lock).changed_gems.map { |g| [g.name, g.platform] })
        .to eq([%w[rake x86_64-linux]])
    end

    it 'treats every gem as changed when there was no lockfile' do
      expect(described_class.new(nil, new_content).changed_gems.map(&:name).uniq.length).to eq(8)
    end
  end

  describe '#downgraded_names' do
    it 'lists gems whose version went down' do
      old_lock = lockfile("    json (3.3.0)\n    rake (13.3.1)")
      new_lock = lockfile("    json (3.2.0)\n    rake (13.4.2)")
      expect(described_class.new(old_lock, new_lock).downgraded_names).to eq(['json'])
    end
  end

  describe '#forced_by_candidates' do
    it 'lists only candidates on the chain of forced upgrades' do
      expect(diff.forced_by_candidates(['prism'], %w[rubocop rake rdoc])).to eq(['rubocop'])
    end

    it 'does not fall back to candidates that merely depend on the gem' do
      expect(diff.forced_by_candidates(['rbs'], %w[rubocop rake])).to be_empty
    end
  end

  describe '#responsible_for' do
    it 'blames candidates that depend on the gem transitively' do
      expect(diff.responsible_for(['prism'], %w[rubocop rake rdoc])).to eq(['rubocop'])
    end

    it 'blames a candidate that is itself the gem' do
      expect(diff.responsible_for(['rake'], %w[rubocop rake])).to eq(['rake'])
    end

    it 'blames a candidate whose update forced a changed parent that needs the gem' do
      expect(diff.responsible_for(['prism'], %w[parallel rake])).to eq(['parallel'])
    end

    it 'blames every requested gem on the chain of forced upgrades' do
      expect(diff.responsible_for(['rubocop-ast'], %w[rubocop parallel])).to eq(%w[rubocop parallel])
    end

    it 'does not blame a gem that shares the dependency but did not force its upgrade' do
      old_lock = lockfile(<<~SPECS.gsub(/^/, '    '))
        rubocop (1.81.7)
          rubocop-ast (>= 1.47)
        rubocop-ast (1.48.0)
        rubocop-rails (2.30.0)
          rubocop (>= 1.72)
      SPECS
      new_lock = lockfile(<<~SPECS.gsub(/^/, '    '))
        rubocop (1.93.0)
          rubocop-ast (>= 1.54)
        rubocop-ast (1.54.0)
        rubocop-rails (2.34.0)
          rubocop (>= 1.75)
      SPECS
      expect(described_class.new(old_lock, new_lock).responsible_for(['rubocop-ast'], %w[rubocop-rails rubocop]))
        .to eq(['rubocop'])
    end

    it 'does not treat dependencies of the too-new gem as responsible' do
      expect(diff.responsible_for(['rubocop-ast'], %w[ast rake])).to be_empty
    end

    it 'blames nothing when no candidate is connected to the gem' do
      expect(diff.responsible_for(['rbs'], %w[rubocop rake])).to be_empty
    end
  end
end
