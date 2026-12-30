# beadview

beads（`bd`）を使っている全リポジトリについて、**止まっているもの / 着手中（動いているもの） / マージ待ち / 最近閉じたもの / 着手できるもの** を一画面に出す。
誰が何をいつから触っているか、何がどんな理由で閉じたかを見るためのもの。

**読み取り専用。** bd は必ず `--readonly` で呼び、`--json` の出力だけを読む。

```sh
ln -s "$PWD/exe/beadview" ~/.local/bin/beadview   # インストール（Ruby 3.3 以上、標準ライブラリのみ）
beadview                      # ghq list で見つかる .beads/ を持つリポジトリ全部
beadview --repo team_wiki     # 絞る（複数可）
beadview --days 7             # 最近閉じたものを7日分
beadview --decisions          # 最近閉じたものに決定（decision）も出す
beadview --json               # JSON で出す
beadview --no-cache           # bd と gh のキャッシュ（既定 ~/.cache/beadview）を読み書きしない
beadview --no-pr              # gh で PR の状態を引かない（オフラインのとき）
```

- **止まっているもの**には、自分も子孫も7日以上更新がない着手中の bead、「閉じ忘れ?」の bead、直接の子がすべて閉じた親（open か in_progress）を古い順に出す。
  `--no-pr` でも「動きなし」と「子がすべて閉じている」は分かる。`--json` では `stalled` に理由を並べ、`working` には着手中の全件を残す
- 「いつから」は `bd history` から最後に in_progress になった時刻を出す。updated_at が変わるまでキャッシュする
- 閉じた人は events journal（`bd events tail`）に記録があればそれ、無ければ担当者を `名前?` として推測表示する
- bead のタイトル・notes・閉じた理由に書かれた `#123` を、そのリポジトリ（origin）の PR として `gh` で引き、行末に状態を出す
  - **閉じ忘れ?**: 着手中なのに、書かれた PR がすべて片付き、1つ以上マージされている
  - **マージ待ち**: 閉じたのに、書かれた PR がまだ開いている（閉じた時期は問わない）
  - beads が持つのは「作業を終えた」まで。「マージされた」は GitHub にしか無いので、その差をここで埋める
  - PR として見つからない番号（issue、新しい順 500 件より古い PR）は表示せず、「閉じ忘れ?」の根拠にもしない
  - 「#40 の続き」のように別件の PR を書いただけでも「閉じ忘れ?」が付くことがある。だから `?` 付き
  - マージ待ちは時期を問わないので、放置された draft PR もずっと残る。それも「止まっている場所」として出す

設計の判断と、bd について調べて分かったことは [docs/design.md](docs/design.md) にある。
