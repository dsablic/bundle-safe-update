# frozen_string_literal: true

require 'tmpdir'

RSpec.describe BundleSafeUpdate::SafeUpdater do
  def lockfile(specs)
    <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
      #{specs.gsub(/^/, '    ')}
      PLATFORMS
        ruby

      DEPENDENCIES
        rake
        rubocop

      BUNDLED WITH
        4.1.2
    LOCK
  end

  let(:original) do
    lockfile(<<~SPECS)
      prism (1.6.0)
      rake (13.3.1)
      rubocop (1.81.7)
        prism (>= 1.4)
    SPECS
  end

  let(:both_updated) do
    lockfile(<<~SPECS)
      prism (2.3.0)
      rake (13.4.2)
      rubocop (1.93.0)
        prism (>= 1.7)
    SPECS
  end

  let(:rake_updated) do
    lockfile(<<~SPECS)
      prism (1.6.0)
      rake (13.4.2)
      rubocop (1.81.7)
        prism (>= 1.4)
    SPECS
  end

  let(:resolutions) { { %w[rake rubocop] => both_updated, %w[rake] => rake_updated } }
  let(:too_new) { [] }
  let(:install_succeeds) { true }
  let(:commands) { [] }
  let(:dir) { Dir.mktmpdir }
  let(:lockfile_path) { File.join(dir, 'Gemfile.lock') }

  let(:envs) { [] }
  let(:runner) do
    lambda do |command, env = {}|
      commands << command
      envs << env
      next install_succeeds if command == described_class::INSTALL_COMMAND

      args = command.drop(described_class::LOCK_COMMAND.length)
      args = args.take(args.index('--cooldown') || args.length)
      resolution = resolutions[args.sort]
      File.write(lockfile_path, resolution) if resolution
      !resolution.nil?
    end
  end

  let(:checker) do
    checker = instance_double(BundleSafeUpdate::GemChecker)
    allow(checker).to receive(:check_all) do |gems|
      gems.map do |gem_info|
        BundleSafeUpdate::GemChecker::CheckResult.new(
          name: gem_info.name, version: gem_info.newest_version, current_version: gem_info.current_version,
          age_days: too_new.include?(gem_info.name) ? 1 : 30, allowed: !too_new.include?(gem_info.name),
          reason: too_new.include?(gem_info.name) ? 'too new' : 'satisfies minimum age'
        )
      end
    end
    checker
  end

  let(:config) { instance_double(BundleSafeUpdate::Config, max_threads: 4, cooldown_days: 14) }
  let(:resolver_cooldown) { false }
  let(:configured_cooldown) { nil }
  let(:bundler_cooldown) do
    BundleSafeUpdate::BundlerCooldown.new(supported: resolver_cooldown, configured_days: configured_cooldown)
  end
  let(:updater) do
    described_class.new(
      config:, lockfile_path:, runner:, checker_factory: ->(_lockfile_path) { checker }, bundler_cooldown:
    )
  end

  before { File.write(lockfile_path, original) }
  after { FileUtils.remove_entry(dir) }

  context 'when every changed gem is old enough' do
    it 'resolves the lockfile and installs' do
      result = updater.update(%w[rake rubocop], lock_only: false)
      expect(result.to_h.slice(:success, :updated, :skipped))
        .to eq(success: true, updated: %w[rake rubocop], skipped: [])
      expect(commands.last).to eq(described_class::INSTALL_COMMAND)
      expect(File.read(lockfile_path)).to eq(both_updated)
    end

    it 'installs exactly the checked lockfile' do
      updater.update(%w[rake rubocop], lock_only: false)
      expect(envs.last).to eq('BUNDLE_FROZEN' => 'true')
    end

    it 'does not install with lock_only' do
      updater.update(%w[rake rubocop], lock_only: true)
      expect(commands).not_to include(described_class::INSTALL_COMMAND)
      expect(File.read(lockfile_path)).to eq(both_updated)
    end
  end

  context 'when a transitive dependency is too new' do
    let(:too_new) { %w[prism] }

    it 'drops only the requested gems that need it and keeps the rest' do
      result = updater.update(%w[rake rubocop], lock_only: false)
      expect(result.to_h.slice(:success, :updated, :skipped))
        .to eq(success: true, updated: %w[rake], skipped: %w[rubocop])
      expect(File.read(lockfile_path)).to eq(rake_updated)
    end

    it 'reports the dependency and the gems that needed it' do
      blocked = updater.update(%w[rake rubocop], lock_only: false).blocked_dependencies
      expect(blocked.map { |b| [b.check_result.name, b.check_result.version, b.needed_by] })
        .to eq([['prism', '2.3.0', %w[rubocop]]])
    end
  end

  describe '.command_runner' do
    it 'runs the command outside the bundle with the given stdout target' do
      allow(described_class).to receive(:system).and_return(true)
      described_class.command_runner(out: :err).call(%w[bundle install], { 'BUNDLE_FROZEN' => 'true' })
      expect(described_class).to have_received(:system)
        .with({ 'BUNDLE_FROZEN' => 'true' }, 'bundle', 'install', out: :err)
    end
  end

  context 'when bundler applies the cooldown during resolution' do
    let(:resolver_cooldown) { true }
    let(:resolutions) { { %w[rake rubocop] => both_updated, %w[rake] => rake_updated, %w[rubocop] => both_updated } }

    it 'passes the cooldown to bundle lock after the gem names, which --update consumes' do
      updater.update(%w[rake rubocop], lock_only: true)
      expect(commands).to eq([described_class::LOCK_COMMAND + %w[rake rubocop --cooldown 14]])
    end

    it 'reports the gems bundler resolved under the cooldown, excluding exempt ones' do
      expect(updater.update(%w[rake rubocop], lock_only: true, exempt: %w[rubocop]).cooled).to eq(%w[rake])
    end

    it 'resolves exempt gems in a separate pass without a cooldown' do
      updater.update(%w[rake rubocop], lock_only: true, exempt: %w[rubocop])
      expect(commands).to eq([
                               described_class::LOCK_COMMAND + %w[rubocop --cooldown 0],
                               described_class::LOCK_COMMAND + %w[rake --cooldown 14]
                             ])
    end
  end

  context 'when the user configured a stricter cooldown in bundler' do
    let(:resolver_cooldown) { true }
    let(:configured_cooldown) { 30 }
    let(:resolutions) { { %w[rake] => rake_updated, %w[rubocop] => both_updated } }

    it 'keeps the stricter cooldown for every pass, exempt gems included' do
      updater.update(%w[rake rubocop], lock_only: true, exempt: %w[rubocop])
      expect(commands).to eq([
                               described_class::LOCK_COMMAND + %w[rubocop --cooldown 30],
                               described_class::LOCK_COMMAND + %w[rake --cooldown 30]
                             ])
    end
  end

  context 'when the user configured a weaker cooldown in bundler' do
    let(:resolver_cooldown) { true }
    let(:configured_cooldown) { 3 }
    let(:resolutions) { { %w[rake] => rake_updated, %w[rubocop] => both_updated } }

    it 'uses our cooldown for checked gems and theirs for exempt gems' do
      updater.update(%w[rake rubocop], lock_only: true, exempt: %w[rubocop])
      expect(commands).to eq([
                               described_class::LOCK_COMMAND + %w[rubocop --cooldown 3],
                               described_class::LOCK_COMMAND + %w[rake --cooldown 14]
                             ])
    end
  end

  context 'when resolution fails only because of an optional gem' do
    let(:resolutions) { { %w[rake] => rake_updated } }

    it 'retries without the optional gems and updates the rest' do
      result = updater.update(%w[rake rubocop], lock_only: true, optional: %w[rubocop])
      expect(result.to_h.slice(:success, :updated, :skipped))
        .to eq(success: true, updated: %w[rake], skipped: %w[rubocop])
      expect(File.read(lockfile_path)).to eq(rake_updated)
    end
  end

  context 'when resolution would downgrade a requested gem' do
    let(:rubocop_downgraded) do
      lockfile(<<~SPECS)
        prism (1.6.0)
        rake (13.4.2)
        rubocop (1.80.0)
          prism (>= 1.4)
      SPECS
    end
    let(:resolutions) { { %w[rake rubocop] => rubocop_downgraded, %w[rake] => rake_updated } }

    it 'keeps the locked version and updates the rest' do
      result = updater.update(%w[rake rubocop], lock_only: true)
      expect(result.to_h.slice(:updated, :skipped)).to eq(updated: %w[rake], skipped: %w[rubocop])
      expect(File.read(lockfile_path)).to eq(rake_updated)
    end
  end

  context 'when bundler does not apply a cooldown' do
    it 'runs bundle lock without the flag' do
      updater.update(%w[rake rubocop], lock_only: true)
      expect(commands).to eq([described_class::LOCK_COMMAND + %w[rake rubocop]])
    end

    it 'reports no gems as resolved under the cooldown' do
      expect(updater.update(%w[rake rubocop], lock_only: true).cooled).to eq([])
    end
  end

  context 'when a requested gem has no newer version that resolves' do
    let(:resolutions) { { %w[rake rubocop] => rake_updated } }

    it 'reports only the gems whose version changed as updated' do
      expect(updater.update(%w[rake rubocop], lock_only: true).updated).to eq(%w[rake])
    end
  end

  context 'when a too-new dependency was forced only by exempt gems' do
    let(:too_new) { %w[prism] }

    it 'treats the dependency as exempt, updates, and reports it' do
      result = updater.update(%w[rake rubocop], lock_only: true, exempt: %w[rubocop])
      expect(result.to_h.slice(:updated, :skipped, :blocked_dependencies, :exempted))
        .to eq(updated: %w[rake rubocop], skipped: [], blocked_dependencies: [], exempted: %w[prism])
      expect(File.read(lockfile_path)).to eq(both_updated)
    end
  end

  context 'when a too-new dependency was forced by an exempt and a checked gem' do
    let(:too_new) { %w[prism] }
    let(:both_need_prism) do
      lockfile(<<~SPECS)
        prism (2.3.0)
        rake (13.4.2)
          prism (>= 2.0)
        rubocop (1.93.0)
          prism (>= 1.7)
      SPECS
    end
    let(:resolutions) { { %w[rake rubocop] => both_need_prism, %w[rubocop] => both_updated } }

    it 'still blocks the checked gem' do
      result = updater.update(%w[rake rubocop], lock_only: true, exempt: %w[rubocop])
      expect(result.skipped).to include('rake')
    end
  end

  context 'when nothing can be updated safely' do
    let(:too_new) { %w[prism rake] }

    it 'restores the original lockfile and skips install' do
      result = updater.update(%w[rake rubocop], lock_only: false)
      expect(result.to_h.slice(:success, :updated, :skipped))
        .to eq(success: true, updated: [], skipped: %w[rake rubocop])
      expect(File.read(lockfile_path)).to eq(original)
      expect(commands).not_to include(described_class::INSTALL_COMMAND)
    end
  end

  context 'when the too-new gem cannot be traced to a requested gem' do
    let(:resolutions) { { %w[rake] => lockfile("prism (2.3.0)\nrake (13.4.2)\nrubocop (1.81.7)\n  prism (>= 1.4)") } }
    let(:too_new) { %w[prism] }

    it 'skips every requested gem rather than guessing' do
      result = updater.update(%w[rake], lock_only: false)
      expect(result.skipped).to eq(%w[rake])
      expect(File.read(lockfile_path)).to eq(original)
    end
  end

  context 'when resolution fails' do
    let(:resolutions) { {} }

    it 'restores the original lockfile and reports failure' do
      result = updater.update(%w[rake], lock_only: false)
      expect(result.success).to be(false)
      expect(File.read(lockfile_path)).to eq(original)
    end
  end

  context 'when install fails' do
    let(:install_succeeds) { false }

    it 'reports failure without listing gems as updated or blocked' do
      result = updater.update(%w[rake rubocop], lock_only: false)
      expect(result.to_h.slice(:success, :updated, :skipped)).to eq(success: false, updated: [], skipped: [])
    end

    it 'restores the original lockfile' do
      updater.update(%w[rake rubocop], lock_only: false)
      expect(File.read(lockfile_path)).to eq(original)
    end
  end

  context 'when checking the resolved lockfile raises' do
    before { allow(checker).to receive(:check_all).and_raise(BundleSafeUpdate::RubygemsApi::ApiError, 'HTTP 429') }

    it 'restores the original lockfile and re-raises' do
      expect { updater.update(%w[rake rubocop], lock_only: false) }
        .to raise_error(BundleSafeUpdate::RubygemsApi::ApiError)
      expect(File.read(lockfile_path)).to eq(original)
    end
  end

  context 'when bundle lock succeeds without writing the lockfile' do
    let(:runner) do
      lambda do |_command, _env = {}|
        FileUtils.rm_f(lockfile_path)
        true
      end
    end

    it 'raises instead of treating the update as unchanged and restores the original' do
      expect { updater.update(%w[rake], lock_only: false) }
        .to raise_error(described_class::LockfileMissing)
      expect(File.read(lockfile_path)).to eq(original)
    end
  end

  context 'when a later round traces the same too-new gem to another requested gem' do
    let(:original) do
      lockfile(<<~SPECS)
        parallel (1.28.0)
        prism (1.6.0)
        rake (13.3.1)
        rubocop (1.81.7)
          parallel (~> 1.10)
          prism (>= 1.4)
      SPECS
    end

    let(:rubocop_forced) do
      lockfile(<<~SPECS)
        parallel (2.3.0)
        prism (2.3.0)
        rake (13.4.2)
        rubocop (1.93.0)
          parallel (>= 1.10)
          prism (>= 1.7)
      SPECS
    end

    let(:rake_only) do
      lockfile(<<~SPECS)
        parallel (1.28.0)
        prism (1.6.0)
        rake (13.4.2)
        rubocop (1.81.7)
          parallel (~> 1.10)
          prism (>= 1.4)
      SPECS
    end

    let(:resolutions) do
      { %w[parallel rake rubocop] => rubocop_forced, %w[parallel rake] => rubocop_forced, %w[rake] => rake_only }
    end
    let(:too_new) { %w[prism] }

    it 'reports the gem once with every gem that needed it' do
      result = updater.update(%w[parallel rake rubocop], lock_only: false)
      expect(result.blocked_dependencies.map { |b| [b.check_result.name, b.needed_by.sort] })
        .to eq([['prism', %w[parallel rubocop]]])
      expect(result.updated).to eq(%w[rake])
      expect(File.read(lockfile_path)).to eq(rake_only)
    end
  end
end
