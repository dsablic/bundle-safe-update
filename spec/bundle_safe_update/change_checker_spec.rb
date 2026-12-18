# frozen_string_literal: true

RSpec.describe BundleSafeUpdate::ChangeChecker do
  let(:config) { instance_double(BundleSafeUpdate::Config, max_threads: 4) }
  let(:gem_checker) { instance_double(BundleSafeUpdate::GemChecker) }
  let(:risk_checker) { instance_double(BundleSafeUpdate::RiskChecker, save_cache: nil) }
  let(:changed) do
    [%w[prism 1.6.0 2.2.0], %w[rake 13.3.1 13.4.2]].map do |name, current_version, newest_version|
      BundleSafeUpdate::OutdatedChecker::OutdatedGem.new(name:, current_version:, newest_version:)
    end
  end
  let(:age_results) do
    [
      BundleSafeUpdate::GemChecker::CheckResult.new(
        name: 'prism', version: '2.2.0', current_version: '1.6.0', age_days: 30, allowed: true,
        reason: 'satisfies minimum age'
      ),
      BundleSafeUpdate::GemChecker::CheckResult.new(
        name: 'rake', version: '13.4.2', current_version: '13.3.1', age_days: 2, allowed: false, reason: 'too new'
      ),
      BundleSafeUpdate::GemChecker::CheckResult.new(
        name: 'gone', version: '1.0.0', current_version: '0.9.0', allowed: false, reason: 'version not found'
      )
    ]
  end
  let(:jump) do
    BundleSafeUpdate::RiskChecker::RiskResult.new(
      gem_name: 'prism', version: '2.2.0', blocked: true,
      signals: [
        BundleSafeUpdate::RiskChecker::RiskSignal.new(type: :version_jump, message: 'major version jump (was 1.6.0)',
                                                      mode: 'block'),
        BundleSafeUpdate::RiskChecker::RiskSignal.new(type: :low_downloads, message: 'low downloads', mode: 'warn')
      ]
    )
  end

  before do
    allow(gem_checker).to receive(:check_all).with(changed).and_return(age_results)
    allow(risk_checker).to receive(:check_all).and_return([jump])
  end

  def checker(risk: true)
    described_class.new(config:, lockfile_path: 'Gemfile.lock', gem_checker:, risk_checker: risk ? risk_checker : nil)
  end

  it 'blocks a changed gem that a blocking risk signal flags, naming only the blocking signals' do
    prism = checker.check_all(changed).find { |result| result.name == 'prism' }
    expect([prism.allowed, prism.reason]).to eq([false, 'risk signal: major version jump (was 1.6.0)'])
  end

  it 'runs risk signals on gems that passed or failed only the age check' do
    checker.check_all(changed)
    expect(risk_checker).to have_received(:check_all).with(age_results.first(2))
  end

  it 'reports a too-new gem that a risk signal flags by its signal, so it cannot be exempted as too new' do
    allow(risk_checker).to receive(:check_all).and_return([jump.dup.tap { |risk| risk.gem_name = 'rake' }])
    rake = checker.check_all(changed).find { |result| result.name == 'rake' }
    expect(rake.reason).to start_with('risk signal:')
  end

  it 'does not save the owner cache' do
    checker.check_all(changed)
    expect(risk_checker).not_to have_received(:save_cache)
  end

  it 'leaves the age check results untouched' do
    checker.check_all(changed)
    expect(age_results.first.allowed).to be(true)
  end

  it 'skips risk signals when they are disabled' do
    expect(checker(risk: false).check_all(changed)).to eq(age_results)
  end
end
