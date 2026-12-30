# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "tmpdir"

class CLITest < Minitest::Test
  include FixtureHelper

  NOW = Time.iso8601("2026-11-08T12:00:00Z")

  # fixture を返す偽の bd。failing に入れたリポジトリ名では BdError を投げる
  class FakeBd
    attr_reader :history_calls, :snapshot_calls

    def initialize(list:, history:, events:, failing: [])
      @list = list
      @history = history
      @events = events
      @failing = failing
      @history_calls = Queue.new
      @snapshot_calls = Queue.new
    end

    def list_all(path)
      raise Beadview::BdError, "database is locked" if @failing.include?(File.basename(path))

      @snapshot_calls << :list
      @list
    end

    def ready(_path)
      @snapshot_calls << :ready
      [{}, {}]
    end

    def history(path, id)
      @history_calls << [path, id]
      @history
    end

    def events(_path)
      @snapshot_calls << :events
      @events
    end
  end

  def setup
    @root = Dir.mktmpdir
    @paths = %w[a b].map do |name|
      File.join(@root, name).tap { FileUtils.mkdir_p(File.join(_1, ".beads")) }
    end
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def fake_bd(failing: [])
    events = fixture("events_tail.txt").lines.filter_map do |line|
      JSON.parse(line)
    rescue JSON::ParserError
      nil
    end
    FakeBd.new(list: fixture_json("list_all.json"), history: fixture_json("history_d4g.json"),
               events: events, failing: failing)
  end

  # pulls を呼んだリポジトリを記録する偽の gh。error を渡すと GhError を投げる
  class FakeGh
    attr_reader :calls

    def initialize(prs: {}, error: nil)
      @prs = prs
      @error = error
      @calls = Queue.new
    end

    def pulls(path)
      @calls << path
      raise Beadview::GhError, @error if @error

      @prs
    end
  end

  def run_cli(argv = [], bd: fake_bd, gh: FakeGh.new)
    out = StringIO.new
    code = Beadview::CLI.run(argv, bd: bd, gh: gh, repo_paths: @paths, cache: Beadview::HistoryCache::NONE,
                             result_cache: Beadview::ResultCache::NONE, now: NOW, out: out)
    [code, out.string]
  end

  def bd_with_notes(id, notes)
    bd_with(id, "notes" => notes)
  end

  def bd_with(id, attrs)
    list = fixture_json("list_all.json").map { _1["id"] == id ? _1.merge(attrs) : _1 }
    fake_bd.tap { |bd| bd.define_singleton_method(:list_all) { |_path| list } }
  end

  # 決定（decision）は作業の記録ではないので、最近閉じたものには既定で出さない
  def test_closed_decisions_are_hidden_by_default
    bd = bd_with("tw-2", "issue_type" => "decision")
    _, text = run_cli(["--repo", "a"], bd: bd)
    _, json = run_cli(["--repo", "a", "--json"], bd: bd)

    refute_match(/称号の判定/, text)
    assert_empty JSON.parse(json)["repos"].first["closed"]
  end

  def test_decisions_option_shows_closed_decisions
    bd = bd_with("tw-2", "issue_type" => "decision")
    _, text = run_cli(["--repo", "a", "--decisions"], bd: bd)

    assert_match(/称号の判定/, text)
  end

  def run_cached(*argv, bd:, gh: FakeGh.new, now: NOW)
    out = StringIO.new
    dir = File.join(@root, "cache")
    code = Beadview::CLI.run(["--repo", "a", *argv], bd: bd, gh: gh, repo_paths: @paths,
                            cache: Beadview::HistoryCache.new(dir: dir),
                            result_cache: Beadview::ResultCache.new(dir: dir), now: now, out: out)
    assert_equal 0, code
    out.string
  end

  def write_manifest(contents)
    dir = File.join(@paths.first, ".beads/embeddeddolt/beads/.dolt/noms")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "manifest"), contents)
  end

  def test_missing_manifest_reads_bd_each_time
    bd = fake_bd
    2.times { run_cached("--no-pr", bd: bd) }

    assert_equal %i[list ready events list ready events], Array.new(6) { bd.snapshot_calls.pop(true) }
  end

  def test_bd_cache_uses_manifest_contents
    bd = fake_bd
    write_manifest("first")
    original = run_cached("--no-pr", bd: bd)
    write_manifest("first")
    assert_equal original, run_cached("--no-pr", bd: bd)
    assert_equal 3, bd.snapshot_calls.size
    assert_equal 2, bd.history_calls.size

    write_manifest("second")
    run_cached("--no-pr", bd: bd)
    assert_equal 6, bd.snapshot_calls.size
  end

  # LANG が無い環境（cron やエージェントの非対話シェル）では外部エンコーディングが US-ASCII になる
  def test_bd_cache_reads_japanese_without_utf8_locale
    bd = fake_bd
    write_manifest("first")
    original = run_cached("--no-pr", bd: bd)
    previous = Encoding.default_external
    Encoding.default_external = Encoding::US_ASCII
    begin
      assert_equal original, run_cached("--no-pr", bd: bd)
    ensure
      Encoding.default_external = previous
    end
    assert_equal 3, bd.snapshot_calls.size
  end

  def test_bd_cache_expires
    bd = fake_bd
    write_manifest("first")
    run_cached("--no-pr", bd: bd)
    run_cached("--no-pr", bd: bd, now: NOW + 599)
    assert_equal 3, bd.snapshot_calls.size
    run_cached("--no-pr", bd: bd, now: NOW + 600)
    assert_equal 6, bd.snapshot_calls.size
  end

  def test_gh_cache_expires_and_preserves_pr_states
    bd = bd_with_notes("tw-1", "PR #261")
    gh = FakeGh.new(prs: { 261 => Beadview::PullRequest.new(number: 261, state: :merged) })
    first = run_cached(bd: bd, gh: gh)
    assert_match(/#261 merged/, first)
    assert_equal first, run_cached(bd: bd, gh: gh)
    run_cached(bd: bd, gh: gh, now: NOW + 299)
    assert_equal 1, gh.calls.size
    run_cached(bd: bd, gh: gh, now: NOW + 300)
    assert_equal 2, gh.calls.size
  end

  def test_failed_events_are_not_cached
    bd = FakeBd.new(list: fixture_json("list_all.json"), history: fixture_json("history_d4g.json"), events: nil)
    write_manifest("first")
    2.times { run_cached("--no-pr", bd: bd) }

    assert_equal 6, bd.snapshot_calls.size
  end

  # bead に新しい PR 番号を書いたら、5分待たずに gh を引き直す
  def test_gh_cache_refetches_when_beads_change
    bd = bd_with_notes("tw-1", "PR #261")
    gh = FakeGh.new(prs: { 261 => Beadview::PullRequest.new(number: 261, state: :merged) })
    write_manifest("first")
    run_cached(bd: bd, gh: gh)
    run_cached(bd: bd, gh: gh)
    assert_equal 1, gh.calls.size

    write_manifest("second")
    run_cached(bd: bd, gh: gh)
    assert_equal 2, gh.calls.size
  end

  def test_no_cache_bypasses_reads_and_writes
    bd = fake_bd
    gh = FakeGh.new
    write_manifest("first")
    cache_dir = File.join(@root, "cache")
    run_cached("--no-cache", bd: bd, gh: gh)
    refute_path_exists cache_dir
    run_cached(bd: bd, gh: gh)
    before = Dir.glob(File.join(cache_dir, "*.json")).to_h { [_1, File.binread(_1)] }
    run_cached("--no-cache", bd: bd, gh: gh, now: NOW + 1)
    assert_equal 9, bd.snapshot_calls.size
    assert_equal 6, bd.history_calls.size
    assert_equal 3, gh.calls.size
    assert_equal before, Dir.glob(File.join(cache_dir, "*.json")).to_h { [_1, File.binread(_1)] }
  end

  def test_forgotten_close_is_flagged
    gh = FakeGh.new(prs: { 261 => Beadview::PullRequest.new(number: 261, state: :merged) })
    _, out = run_cli(["--repo", "a"], bd: bd_with_notes("tw-1", "PR #261 を作成。CI/マージ待ち"), gh: gh)

    assert_match(/tw-1.*閉じ忘れ\? #261 merged$/, out)
    assert_includes out.split("\n\n").first, "tw-1"
  end

  def test_stalled_reasons_share_one_line_and_json_keeps_working
    gh = FakeGh.new(prs: { 33 => Beadview::PullRequest.new(number: 33, state: :merged) })
    bd = bd_with("tw-1", "notes" => "#33", "updated_at" => "2026-10-23T12:00:00Z")
    _, out = run_cli(["--repo", "a"], bd: bd, gh: gh)
    _, json = run_cli(["--repo", "a", "--json"], bd: bd, gh: gh)
    repo = JSON.parse(json)["repos"].first

    assert_equal 1, out.scan("tw-1").size
    assert_match(/tw-1.*16日動きなし · 閉じ忘れ\? #33 merged$/, out.split("\n\n").first)
    assert_equal %w[tw-1 tw-3], repo["working"].map { _1["id"] }
    assert_equal true, repo["working"].first["stale"]
    assert_equal [{ "id" => "tw-1", "title" => "資料一覧のフィルタを足す", "assignee" => "tominocle-codex",
                    "status" => "in_progress", "last_activity" => "2026-10-23T12:00:00Z", "idle_days" => 16,
                    "reasons" => %w[idle maybe_unclosed], "prs" => [{ "number" => 33, "state" => "merged" }] }],
                 repo["stalled"]

    _, offline = run_cli(["--repo", "a", "--no-pr"], bd: bd)
    assert_match(/tw-1.*16日動きなし$/, offline.split("\n\n").first)
  end

  def test_gh_failure_keeps_the_rest
    code, out = run_cli(["--repo", "a"], gh: FakeGh.new(error: "gh が見つかりません"))

    assert_equal 0, code
    assert_match(/^a\s+tw-1/, out)
    assert_includes out, "a: gh が見つかりません"
  end

  # gh の返した形が想定外でも、beads の表示は止めない
  def test_unexpected_gh_error_keeps_the_rest
    gh = FakeGh.new
    gh.define_singleton_method(:pulls) { |_path| nil.downcase }
    code, out = run_cli(["--repo", "a"], gh: gh)

    assert_equal 0, code
    assert_match(/^a\s+tw-1/, out)
    assert_match(/^a: .*downcase/, out)
  end

  def test_slow_gh_times_out
    gh = FakeGh.new
    gh.define_singleton_method(:pulls) { |_path| sleep 5 }
    out = StringIO.new
    started = Time.now
    Beadview::CLI.run(["--repo", "a"], bd: fake_bd, gh: gh, gh_timeout: 0.1, repo_paths: @paths,
                                       cache: Beadview::HistoryCache::NONE, result_cache: Beadview::ResultCache::NONE, now: NOW, out: out)

    assert_operator Time.now - started, :<, 2
    assert_match(/^a: gh が 0.1 秒で返りませんでした/, out.string)
    assert_match(/^a\s+tw-1/, out.string)
  end

  def test_no_pr_skips_gh
    gh = FakeGh.new
    _, out = run_cli(["--no-pr"], gh: gh)

    assert_empty gh.calls
    refute_includes out, "── マージ待ち"
  end

  def test_outputs_all_sections_for_two_repos
    code, out = run_cli

    assert_equal 0, code
    assert_includes out, "── 着手中（動いているもの）"
    assert_includes out, "── 最近閉じたもの（3日以内）"
    assert_includes out, "a 2件 / b 2件"
    assert_equal 2, out.lines.count { _1.include?("資料一覧のフィルタを足す") }
    assert_includes out, "tominocle-codex"
  end

  def test_one_failing_repo_does_not_hide_others
    code, out = run_cli(bd: fake_bd(failing: ["a"]))

    assert_equal 0, code
    assert_match(/^b\s+tw-1/, out)
    assert_includes out, "a: database is locked"
  end

  def test_malformed_time_in_one_repo_does_not_crash
    bad = fixture_json("list_all.json").map { _1["id"] == "tw-2" ? _1.merge("closed_at" => "not-a-time") : _1 }
    bd = fake_bd
    bd.define_singleton_method(:list_all) { |path| File.basename(path) == "a" ? bad : super(path) }
    code, out = run_cli(bd: bd)

    assert_equal 0, code
    assert_match(/^a: /, out)
    assert_match(/^b\s+tw-1/, out)
  end

  def test_unwritable_cache_still_shows_since
    Dir.mktmpdir do |dir|
      blocker = File.join(dir, "file")
      File.write(blocker, "")
      out = StringIO.new
      write_manifest("first")
      cache_dir = File.join(blocker, "sub")
      Beadview::CLI.run([], bd: fake_bd, gh: FakeGh.new, repo_paths: @paths,
                            cache: Beadview::HistoryCache.new(dir: cache_dir),
                            result_cache: Beadview::ResultCache.new(dir: cache_dir), now: NOW, out: out)

      refute_includes out.string, "読み込めなかったリポジトリ"
      assert_includes out.string, "日前から"
    end
  end

  def test_all_failing_returns_1
    code, = run_cli(bd: fake_bd(failing: %w[a b]))

    assert_equal 1, code
  end

  def test_history_called_only_for_in_progress
    bd = fake_bd
    run_cli(bd: bd)
    ids = Array.new(bd.history_calls.size) { bd.history_calls.pop }.map(&:last).sort

    assert_equal %w[tw-1 tw-1 tw-3 tw-3], ids
  end

  # started_at は最初の着手時刻のまま残り、戻してから再着手しても更新されない（bd 1.3.2 で確認）。
  # だから使わず、history の「最後に着手中になった時刻」を出す
  def test_started_at_is_ignored_in_favor_of_history
    list = fixture_json("list_all.json").map { _1["id"] == "tw-1" ? _1.merge("started_at" => "2026-10-01T00:00:00Z") : _1 }
    bd = fake_bd
    bd.define_singleton_method(:list_all) { |_path| list }
    _, out = run_cli(["--json", "--repo", "a"], bd: bd)
    working = JSON.parse(out)["repos"][0]["working"].to_h { [_1["id"], _1["since"]] }
    expected = Beadview::Timeline.in_progress_since(entries: fixture_json("history_d4g.json"))

    assert_equal expected.iso8601, working["tw-1"]
  end

  def test_repo_filter
    _, out = run_cli(["--repo", "b"])

    assert_includes out, "b 2件"
    refute_match(/^a\s/, out)
    refute_includes out, "a 2件"
  end

  def test_unknown_repo_name_is_an_error
    code, out = run_cli(["--repo", "b", "--repo", "nope"])

    assert_equal 2, code
    assert_includes out, "nope"
    assert_includes out, "a, b"
    refute_includes out, "── 着手中"
  end

  def test_missing_ghq_is_reported_without_backtrace
    missing = ->(_argv) { raise Errno::ENOENT, "ghq" }
    out = StringIO.new
    code = Beadview::CLI.run([], bd: fake_bd, runner: missing, cache: Beadview::HistoryCache::NONE, result_cache: Beadview::ResultCache::NONE, now: NOW, out: out)

    assert_equal 2, code
    assert_includes out.string, "ghq"
    refute_includes out.string, "Errno"
  end

  def test_json_flag
    _, out = run_cli(["--json", "--days", "5"])
    data = JSON.parse(out)

    assert_equal 5, data["days"]
    assert_equal %w[a b], data["repos"].map { _1["name"] }
  end

  def test_help
    code, out = run_cli(["-h"])

    assert_equal 0, code
    assert_equal "beadview — beads の作業状況を一画面で見る（読み取り専用）", out.lines.first.chomp
  end
end
