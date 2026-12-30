# frozen_string_literal: true

require "time"

module Beadview
  Working = Data.define(:id, :title, :assignee, :since, :prs) do
    def initialize(prs: [], **) = super

    # 書かれた番号がすべて片付いた PR で、1つはマージされている。作業は終わっていて、閉じ忘れの疑いがある。
    # 「#40 の続き」のように別件の PR を書いただけでも当たるので、表示は「?」付きにする
    def stale? = prs.any? && prs.all?(&:finished?) && prs.any? { _1.state == :merged }
  end

  Closed = Data.define(:id, :title, :closed_at, :reason, :closer, :guessed, :prs) do
    def initialize(prs: [], **) = super
  end

  Stalled = Data.define(:id, :title, :assignee, :status, :last_activity, :idle_days, :reasons, :prs)

  RepoView = Data.define(:repo, :working, :stalled, :closed, :awaiting, :ready_count, :error, :pr_error) do
    def initialize(stalled: [], awaiting: [], pr_error: nil, **) = super
  end

  module Snapshot
    DAY = 86_400
    IDLE_DAYS = 7

    module_function

    # decisions: 決定（decision）も最近閉じたものに含めるか。決定は作業の記録ではないので既定で外す
    def build(repo:, issues:, ready:, since_by_id:, closers:, now:, days:, prs: {}, pr_error: nil, decisions: false)
      work = working(issues, since_by_id, prs)
      RepoView.new(
        repo: repo,
        working: work,
        stalled: stalled(issues, work.to_h { [_1.id, _1] }, prs, now),
        closed: closed(decisions ? issues : issues.reject { _1["issue_type"] == "decision" }, closers, prs,
                       now - (days * DAY)),
        awaiting: awaiting(issues, closers, prs),
        ready_count: ready.size,
        error: nil,
        pr_error: pr_error
      )
    end

    def failed(repo:, message:)
      RepoView.new(repo: repo, working: [], closed: [], ready_count: nil, error: message)
    end

    def working(issues, since_by_id, prs)
      issues
        .select { _1["status"] == "in_progress" }
        .map do
          Working.new(id: _1["id"], title: _1["title"], assignee: _1["assignee"], since: since_by_id[_1["id"]],
                      prs: PullRequests.lookup(_1, prs))
        end
    end

    # 新しい更新から親へ伝える。一度時刻が決まった親で止めるので、循環があっても各 id は一度しか通らない。
    def last_activity(issues)
      parents = issues.to_h { [_1["id"], _1["parent"]] }
      updates = issues.filter_map do |issue|
        [Time.iso8601(issue["updated_at"].to_s), issue["id"]]
      rescue ArgumentError
        nil
      end
      latest = {}
      updates.sort.reverse_each do |at, id|
        while id && !latest.key?(id)
          latest[id] = at
          id = parents[id]
        end
      end
      latest
    end

    def stalled(issues, working_by_id, prs, now)
      children = issues.group_by { _1["parent"] }
      latest = last_activity(issues)
      issues.filter_map do |issue|
        id = issue["id"]
        work = working_by_id[id]
        next unless work || issue["status"] == "open"

        direct = children[id]
        at = latest[id]
        days = at && (now - at).div(DAY)
        reasons = []
        reasons << :idle if work && days && days >= IDLE_DAYS
        reasons << :maybe_unclosed if work&.stale?
        reasons << :children_closed if direct&.all? { _1["status"] == "closed" }
        next if reasons.empty?

        Stalled.new(id: id, title: issue["title"], assignee: issue["assignee"], status: issue["status"],
                    last_activity: at, idle_days: days, reasons: reasons, prs: work&.prs || PullRequests.lookup(issue, prs))
      end
    end

    def closed(issues, closers, prs, cutoff)
      closed_items(issues, closers, prs).select { _1.closed_at >= cutoff }
    end

    # 閉じたのに PR がまだ開いている。時期は問わない
    def awaiting(issues, closers, prs)
      closed_items(issues, closers, prs).select { |item| item.prs.any?(&:pending?) }
    end

    def closed_items(issues, closers, prs)
      issues
        .select { _1["status"] == "closed" && _1["closed_at"] }
        .map { closed_item(_1, Time.iso8601(_1["closed_at"]), closers[_1["id"]], PullRequests.lookup(_1, prs)) }
        .sort_by { -_1.closed_at.to_f }
    end

    # events に記録があればそれを、無ければ担当者を推測として使う
    def closed_item(issue, at, recorded, prs)
      Closed.new(id: issue["id"], title: issue["title"], closed_at: at, reason: issue["close_reason"],
                 closer: recorded || issue["assignee"], guessed: recorded.nil?, prs: prs)
    end
  end
end
