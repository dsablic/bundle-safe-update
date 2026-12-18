# frozen_string_literal: true

RSpec.describe BundleSafeUpdate::CLI do
  let(:cli) { described_class.new }

  describe 'exit codes' do
    it 'defines EXIT_SUCCESS as 0' do
      expect(described_class::EXIT_SUCCESS).to eq(0)
    end

    it 'defines EXIT_VIOLATIONS as 1' do
      expect(described_class::EXIT_VIOLATIONS).to eq(1)
    end

    it 'defines EXIT_ERROR as 2' do
      expect(described_class::EXIT_ERROR).to eq(2)
    end
  end

  describe '#run' do
    let(:outdated_checker) { instance_double(BundleSafeUpdate::OutdatedChecker) }
    let(:gem_checker) { instance_double(BundleSafeUpdate::GemChecker) }
    let(:risk_checker) { instance_double(BundleSafeUpdate::RiskChecker) }
    let(:audit_checker) { instance_double(BundleSafeUpdate::AuditChecker) }

    before do
      allow(BundleSafeUpdate::AuditChecker).to receive(:new).and_return(audit_checker)
      allow(audit_checker).to receive(:check).and_return(
        BundleSafeUpdate::AuditChecker::AuditResult.new(available: true, vulnerabilities: [], error: nil)
      )
      allow(BundleSafeUpdate::OutdatedChecker).to receive(:new).and_return(outdated_checker)
      allow(BundleSafeUpdate::GemChecker).to receive(:new).and_return(gem_checker)
      allow(BundleSafeUpdate::RiskChecker).to receive(:new).and_return(risk_checker)
      allow(risk_checker).to receive(:check_all).and_return([])
      allow(risk_checker).to receive(:save_cache)

      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?)
        .with(File.join(Dir.home, '.bundle-safe-update.yml'))
        .and_return(false)
      allow(File).to receive(:exist?)
        .with(File.join(Dir.pwd, '.bundle-safe-update.yml'))
        .and_return(false)
    end

    context 'with no outdated gems' do
      before do
        allow(outdated_checker).to receive(:outdated_gems).and_return([])
      end

      it 'returns success' do
        expect(cli.run([])).to eq(0)
      end

      it 'writes verbose progress to stderr so --json output stays valid' do
        output = nil
        expect { output = capture_stdout { cli.run(['--json', '--verbose']) } }
          .to output(/Checking gem versions/).to_stderr
        expect(JSON.parse(output)['ok']).to be(true)
      end

      it 'honors verbose set in a config file' do
        allow(File).to receive(:exist?).with(File.join(Dir.pwd, '.bundle-safe-update.yml')).and_return(true)
        allow(YAML).to receive(:safe_load_file).and_call_original
        allow(YAML).to receive(:safe_load_file)
          .with(File.join(Dir.pwd, '.bundle-safe-update.yml')).and_return('verbose' => true)
        expect { cli.run([]) }.to output(/Checking gem versions/).to_stdout
      end

      it 'outputs JSON with ok: true when --json flag' do
        expect { cli.run(['--json']) }
          .to output(/"ok": true/).to_stdout
      end
    end

    context 'with allowed gems' do
      let(:gem_info) do
        BundleSafeUpdate::OutdatedChecker::OutdatedGem.new(
          name: 'rails',
          current_version: '7.0.8',
          newest_version: '7.1.3.2'
        )
      end

      let(:check_result) do
        BundleSafeUpdate::GemChecker::CheckResult.new(
          name: 'rails',
          version: '7.1.3.2',
          age_days: 42,
          allowed: true,
          reason: 'satisfies minimum age'
        )
      end

      before do
        allow(outdated_checker).to receive(:outdated_gems).and_return([gem_info])
        allow(gem_checker).to receive(:check_all).and_return([check_result])
      end

      it 'returns success' do
        expect(cli.run([])).to eq(0)
      end

      it 'outputs OK message' do
        expect { cli.run([]) }
          .to output(/OK: rails.*satisfies minimum age/).to_stdout
      end
    end

    context 'with blocked gems' do
      let(:gem_info) do
        BundleSafeUpdate::OutdatedChecker::OutdatedGem.new(
          name: 'nokogiri',
          current_version: '1.16.2',
          newest_version: '1.16.4'
        )
      end

      let(:check_result) do
        BundleSafeUpdate::GemChecker::CheckResult.new(
          name: 'nokogiri',
          version: '1.16.4',
          age_days: 3,
          allowed: false,
          reason: 'too new'
        )
      end

      before do
        allow(outdated_checker).to receive(:outdated_gems).and_return([gem_info])
        allow(gem_checker).to receive(:check_all).and_return([check_result])
      end

      it 'returns violations exit code' do
        expect(cli.run([])).to eq(1)
      end

      it 'outputs BLOCKED message' do
        expect { cli.run([]) }
          .to output(/BLOCKED: nokogiri.*published 3 days ago/).to_stdout
      end

      it 'outputs violation count' do
        expect { cli.run([]) }
          .to output(/1 gem\(s\) violate minimum release age/).to_stdout
      end

      context 'with --json flag' do
        it 'outputs JSON with blocked gems' do
          output = capture_stdout { cli.run(['--json']) }
          json = JSON.parse(output)

          expect(json['ok']).to be(false)
          expect(json['blocked'].length).to eq(1)
          expect(json['blocked'].first['name']).to eq('nokogiri')
          expect(json['blocked'].first['age_days']).to eq(3)
        end

        it 'still writes the JSON report when a later check raises' do
          allow(risk_checker).to receive(:check_all).and_raise(StandardError, 'network down')
          output = capture_stdout { cli.run(['--json']) }
          expect(JSON.parse(output)['blocked'].length).to eq(1)
        end
      end
    end

    context 'with --dry-run flag' do
      it 'returns success without checking gems' do
        expect(outdated_checker).not_to receive(:outdated_gems)
        expect(cli.run(['--dry-run'])).to eq(0)
      end

      it 'outputs configuration' do
        expect { cli.run(['--dry-run']) }
          .to output(/Cooldown days: 14.*Update: false/m).to_stdout
      end
    end

    context 'with --cooldown flag' do
      before do
        allow(outdated_checker).to receive(:outdated_gems).and_return([])
      end

      it 'uses custom cooldown days' do
        expect { cli.run(['--dry-run', '--cooldown', '30']) }
          .to output(/Cooldown days: 30/).to_stdout
      end
    end

    context 'on error' do
      before do
        allow(outdated_checker).to receive(:outdated_gems)
          .and_raise(StandardError, 'Something went wrong')
      end

      it 'returns error exit code' do
        expect(cli.run([])).to eq(2)
      end

      it 'outputs error message' do
        expect { cli.run([]) }
          .to output(/Error: Something went wrong/).to_stderr
      end
    end

    context 'with --update flag' do
      let(:allowed_gem) do
        BundleSafeUpdate::OutdatedChecker::OutdatedGem.new(
          name: 'rails',
          current_version: '7.0.8',
          newest_version: '7.1.3.2'
        )
      end

      let(:blocked_gem) do
        BundleSafeUpdate::OutdatedChecker::OutdatedGem.new(
          name: 'nokogiri',
          current_version: '1.16.2',
          newest_version: '1.16.4'
        )
      end

      let(:allowed_result) do
        BundleSafeUpdate::GemChecker::CheckResult.new(
          name: 'rails',
          version: '7.1.3.2',
          age_days: 42,
          allowed: true,
          reason: 'satisfies minimum age'
        )
      end

      let(:blocked_result) do
        BundleSafeUpdate::GemChecker::CheckResult.new(
          name: 'nokogiri',
          version: '1.16.4',
          age_days: 3,
          allowed: false,
          reason: 'too new'
        )
      end

      let(:safe_updater) { instance_double(BundleSafeUpdate::SafeUpdater) }
      let(:update_result) do
        BundleSafeUpdate::SafeUpdater::Result.new(
          success: true, updated: ['rails'], skipped: [], blocked_dependencies: []
        )
      end

      before do
        allow(BundleSafeUpdate::SafeUpdater).to receive(:new).and_return(safe_updater)
        allow(safe_updater).to receive_messages(update: update_result, resolver_cooldown?: false)
        allow(safe_updater).to receive(:lock_commands) do |names, **|
          [BundleSafeUpdate::SafeUpdater::LOCK_COMMAND + names]
        end
      end

      context 'when there are allowed gems' do
        before do
          allow(outdated_checker).to receive(:outdated_gems).and_return([allowed_gem])
          allow(gem_checker).to receive(:check_all).and_return([allowed_result])
        end

        it 'updates allowed gems' do
          cli.run(['--update'])
          expect(safe_updater).to have_received(:update).with(['rails'], lock_only: false, exempt: [], optional: [])
        end

        it 'outputs success message when update succeeds' do
          expect { cli.run(['--update']) }
            .to output(/Bundle updated successfully: rails/).to_stdout
        end

        context 'when the update fails' do
          let(:update_result) do
            BundleSafeUpdate::SafeUpdater::Result.new(
              success: false, updated: [], skipped: [], blocked_dependencies: []
            )
          end

          it 'outputs failure message' do
            expect { cli.run(['--update']) }
              .to output(/Bundle update failed/).to_stdout
          end

          it 'returns error exit code' do
            expect(cli.run(['--update'])).to eq(2)
          end

          it 'returns error exit code even with --warn-only' do
            expect(cli.run(['--update', '--warn-only'])).to eq(2)
          end

          it 'reports ok: false in JSON' do
            json = JSON.parse(capture_stdout { cli.run(['--update', '--json']) })
            expect([json['ok'], json['update']['success']]).to eq([false, false])
          end
        end

        context 'when the update raises in JSON mode' do
          before { allow(safe_updater).to receive(:update).and_raise(StandardError, 'rubygems.org returned 429') }

          it 'writes a JSON error report to stdout' do
            json = JSON.parse(capture_stdout { cli.run(['--update', '--json']) })
            expect(json).to eq('ok' => false, 'error' => 'rubygems.org returned 429')
          end
        end

        context 'when a dependency of the update is too new' do
          let(:update_result) do
            dependency = BundleSafeUpdate::GemChecker::CheckResult.new(
              name: 'actionpack', version: '7.1.3.2', age_days: 2, allowed: false, reason: 'too new'
            )
            BundleSafeUpdate::SafeUpdater::Result.new(
              success: true, updated: [], skipped: ['rails'],
              blocked_dependencies: [
                BundleSafeUpdate::SafeUpdater::BlockedDependency.new(check_result: dependency, needed_by: ['rails'])
              ]
            )
          end

          it 'reports a risk-blocked dependency with its signal, not its age' do
            dependency = BundleSafeUpdate::GemChecker::CheckResult.new(
              name: 'actionpack', version: '8.0.0', age_days: 40, allowed: false,
              reason: 'risk signal: major version jump (was 7.1.3)'
            )
            update_result.blocked_dependencies.first.check_result = dependency
            expect { cli.run(['--update']) }
              .to output(/BLOCKED: actionpack \(8.0.0\) - risk signal: major version jump .*needed to update/).to_stdout
          end

          it 'reports the dependency and the update that needed it' do
            expect { cli.run(['--update']) }
              .to output(/BLOCKED: actionpack \(7.1.3.2\) - published 2 days ago .*needed to update rails/).to_stdout
          end

          it 'lists the gem as skipped' do
            expect { cli.run(['--update']) }
              .to output(/Skipped 1 blocked gem\(s\): rails/).to_stdout
          end

          it 'returns violations exit code' do
            expect(cli.run(['--update'])).to eq(1)
          end
        end
      end

      context 'when there are mixed allowed and blocked gems' do
        before do
          allow(outdated_checker).to receive(:outdated_gems)
            .and_return([allowed_gem, blocked_gem])
          allow(gem_checker).to receive(:check_all)
            .and_return([allowed_result, blocked_result])
        end

        it 'updates only allowed gems' do
          cli.run(['--update'])
          expect(safe_updater).to have_received(:update).with(['rails'], lock_only: false, exempt: [], optional: [])
        end

        it 'outputs skipped gems message' do
          expect { cli.run(['--update']) }
            .to output(/Skipped 1 blocked gem\(s\): nokogiri/).to_stdout
        end

        it 'returns violations exit code even after update' do
          expect(cli.run(['--update'])).to eq(1)
        end
      end

      context 'when all gems are blocked' do
        before do
          allow(outdated_checker).to receive(:outdated_gems).and_return([blocked_gem])
          allow(gem_checker).to receive(:check_all).and_return([blocked_result])
        end

        it 'does not update' do
          cli.run(['--update'])
          expect(safe_updater).not_to have_received(:update)
        end
      end

      context 'when bundler can apply the cooldown during resolution' do
        let(:ignored_gem) do
          BundleSafeUpdate::OutdatedChecker::OutdatedGem.new(
            name: 'pg', current_version: '1.5.0', newest_version: '1.6.0'
          )
        end

        let(:ignored_result) do
          BundleSafeUpdate::GemChecker::CheckResult.new(
            name: 'pg', version: '1.6.0', age_days: nil, allowed: true, reason: 'ignored'
          )
        end

        before do
          allow(safe_updater).to receive(:resolver_cooldown?).and_return(true)
          allow(outdated_checker).to receive(:outdated_gems).and_return([allowed_gem, blocked_gem, ignored_gem])
          allow(gem_checker).to receive(:check_all).and_return([allowed_result, blocked_result, ignored_result])
        end

        it 'also updates gems whose newest version is too new, letting bundler pick an older one' do
          cli.run(['--update'])
          expect(safe_updater).to have_received(:update)
            .with(%w[rails pg nokogiri], lock_only: false, exempt: ['pg'], optional: ['nokogiri'])
        end

        it 'does not count a too-new gem that bundler resolved under the cooldown as a violation' do
          allow(safe_updater).to receive(:update).and_return(
            BundleSafeUpdate::SafeUpdater::Result.new(
              success: true, updated: %w[rails nokogiri], skipped: [], blocked_dependencies: [],
              cooled: %w[rails nokogiri]
            )
          )
          expect(cli.run(['--update'])).to eq(0)
        end

        it 'still counts a too-new gem that the update skipped as a violation' do
          allow(safe_updater).to receive(:update).and_return(
            BundleSafeUpdate::SafeUpdater::Result.new(
              success: true, updated: %w[rails], skipped: %w[nokogiri], blocked_dependencies: [], cooled: %w[rails]
            )
          )
          expect(cli.run(['--update'])).to eq(1)
        end

        context 'when bundler resolved a too-new gem under the cooldown' do
          before do
            allow(safe_updater).to receive(:update).and_return(
              BundleSafeUpdate::SafeUpdater::Result.new(
                success: true, updated: %w[rails], skipped: [], blocked_dependencies: [],
                cooled: %w[rails nokogiri]
              )
            )
          end

          it 'describes the gem as within the cooldown rather than a violation' do
            expect { cli.run(['--update']) }
              .to output(/1 gem\(s\) have a newest version within the cooldown/).to_stdout
          end

          it 'reports the gem as held back, not skipped' do
            expect { cli.run(['--update']) }
              .to output(/Held back by the cooldown: nokogiri/).to_stdout
            expect { cli.run(['--update']) }.not_to output(/Skipped/).to_stdout
          end

          it 'writes only JSON to stdout, after the update' do
            output = capture_stdout { cli.run(['--update', '--json']) }
            json = JSON.parse(output)
            expect(json.slice('ok', 'blocked')).to eq('ok' => true, 'blocked' => [])
            expect(json['update'].slice('success', 'updated', 'held_back'))
              .to eq('success' => true, 'updated' => %w[rails], 'held_back' => %w[nokogiri])
          end

          it 'sends bundler output to stderr in JSON mode' do
            allow(BundleSafeUpdate::SafeUpdater).to receive(:command_runner).and_call_original
            capture_stdout { cli.run(['--update', '--json']) }
            expect(BundleSafeUpdate::SafeUpdater).to have_received(:command_runner).with(out: :err)
          end

          it 'sends update messages to stderr in JSON mode' do
            expect { capture_stdout { cli.run(['--update', '--json']) } }
              .to output(/Held back by the cooldown: nokogiri/).to_stderr
          end
        end

        context 'when the update accepted a too-new gem as a dependency of exempt gems' do
          before do
            allow(safe_updater).to receive(:update).and_return(
              BundleSafeUpdate::SafeUpdater::Result.new(
                success: true, updated: %w[rails pg], skipped: [], blocked_dependencies: [],
                cooled: %w[rails], exempted: %w[nokogiri]
              )
            )
          end

          it 'reports it as allowed, not skipped or held back, and exits successfully' do
            output = capture_stdout { expect(cli.run(['--update'])).to eq(0) }
            expect(output).to match(/Allowed as dependencies of exempt gems: nokogiri/)
            expect(output).not_to match(/Skipped|Held back/)
          end
        end

        it 'checks the update against owners as they were before the initial risk check recorded new ones' do
          owners = { 'owners' => { 'rails' => %w[dhh] } }
          baseline = BundleSafeUpdate::RiskCache.new(cache_path: File::NULL, data: owners)
          allow(BundleSafeUpdate::RiskCache).to receive(:new).and_call_original
          allow(BundleSafeUpdate::RiskCache).to receive(:new).with(no_args).and_return(baseline)
          allow(BundleSafeUpdate::RiskChecker).to receive(:new) do |cache:, **|
            cache.update_owners('rails', %w[attacker])
            risk_checker
          end
          factory = nil
          allow(BundleSafeUpdate::SafeUpdater).to receive(:new) do |checker_factory:, **|
            factory = checker_factory
            safe_updater
          end
          allow(BundleSafeUpdate::ChangeChecker).to receive(:new) { |risk_cache:, **| risk_cache.owners_for('rails') }
          capture_stdout { cli.run(['--update']) }
          expect(factory.call('Gemfile.lock')).to eq(%w[dhh])
        end

        it 'gives the reason for each blocked dependency in JSON' do
          dependency = BundleSafeUpdate::GemChecker::CheckResult.new(
            name: 'actionpack', version: '8.0.0', age_days: 400, allowed: false, reason: 'risk signal: low downloads'
          )
          blocked = BundleSafeUpdate::SafeUpdater::BlockedDependency.new(check_result: dependency, needed_by: ['rails'])
          result = BundleSafeUpdate::SafeUpdater::Result.new(
            success: true, updated: [], skipped: ['rails'], blocked_dependencies: [blocked]
          )
          allow(safe_updater).to receive(:update).and_return(result)
          json = JSON.parse(capture_stdout { cli.run(['--update', '--json']) })
          expect(json.dig('update', 'blocked_dependencies', 0, 'reason')).to eq('risk signal: low downloads')
        end

        it 'does not list a gem that bundler updated as skipped' do
          allow(safe_updater).to receive(:update).and_return(
            BundleSafeUpdate::SafeUpdater::Result.new(
              success: true, updated: %w[rails pg nokogiri], skipped: [], blocked_dependencies: []
            )
          )
          expect { cli.run(['--update']) }.not_to output(/Skipped/).to_stdout
        end
      end

      context 'when no outdated gems' do
        before do
          allow(outdated_checker).to receive(:outdated_gems).and_return([])
        end

        it 'does not update' do
          cli.run(['--update'])
          expect(safe_updater).not_to have_received(:update)
        end
      end

      context 'with --no-update after --update' do
        before do
          allow(outdated_checker).to receive(:outdated_gems).and_return([allowed_gem])
          allow(gem_checker).to receive(:check_all).and_return([allowed_result])
        end

        it 'does not update' do
          cli.run(['--update', '--no-update'])
          expect(safe_updater).not_to have_received(:update)
        end
      end

      context 'with --lock-only flag' do
        before do
          allow(outdated_checker).to receive(:outdated_gems).and_return([allowed_gem])
          allow(gem_checker).to receive(:check_all).and_return([allowed_result])
        end

        it 'updates the lock file only' do
          cli.run(['--update', '--lock-only'])
          expect(safe_updater).to have_received(:update).with(['rails'], lock_only: true, exempt: [], optional: [])
        end

        it 'outputs lock-only message' do
          expect { cli.run(['--update', '--lock-only']) }
            .to output(/Updating lock file for 1 gem\(s\)/).to_stdout
        end

        it 'outputs the bundle lock command' do
          expect { cli.run(['--update', '--lock-only']) }
            .to output(/Running: bundle lock --conservative --update rails/).to_stdout
        end
      end
    end
  end

  def capture_stdout
    original_stdout = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original_stdout
  end
end
