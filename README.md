# bundle-share

同じリポジトリの作業ディレクトリを複数持つときに、Bundler の gem を、ディスクを共有しつつ、作業ディレクトリごとに「その `Gemfile.lock` の gem だけ」が見える形で持つための、小さな bash スクリプト。

作業ディレクトリの持ち方はどちらでもよい。

- `git worktree add` で、1つのリポジトリから複数の worktree を作る
- 同じリポジトリを、`git clone` で、別々のディレクトリに複数 clone する

図を使った説明は [説明ページ](https://rytkmt.github.io/bundle-share/)。

> このツールは、作者が自分の環境を整えるために作ったものです。仕様は、予告なく変わることがあります。そのまま使い続けるより、必要に応じて fork して、自分の環境に合わせて使ってください。

## 解決すること

作業ディレクトリを増やすたびに、`vendor/bundle` に同じ gem が丸ごと入り直す。大きな Rails アプリだと、1つあたり 1GB 前後、`bundle install` に数分かかる。

bundle-share は、gem の実体をリポジトリ単位のキャッシュに1つだけ置き、各作業ディレクトリの `vendor/bundle` にはハードリンクで複製する。

- ディスク: gem の実体は1つ。作業ディレクトリごとの増分は、ハードリンクにできたファイルについては、ほぼない
- 時間: キャッシュにある gem は、取得もコンパイルもしない
- 見え方: `vendor/bundle` は実ファイルで、clean の後は、その作業ディレクトリの `Gemfile.lock` の gem だけが残る
- 互換性: Bundler の標準の置き場（`vendor/bundle`）と標準の構造のまま。`bundle exec` などは、そのまま動く

## 動きのイメージ

`myapp` というリポジトリで、作業ディレクトリを増やし、gem を更新し、作業ディレクトリを消すまでを追う。gem の名前とバージョンは説明用の例。

1. 最初の作業ディレクトリ（`~/src/myapp`）で `bundle install` する。キャッシュは空なので、通常と同じように gem を取得してコンパイルする。成功したら、新しく入った gem をキャッシュへ登録する（sync）。この1回だけは、通常と同じ時間がかかる。
2. `git worktree add ../myapp-feature-a feature-a` で作業ディレクトリを増やし、そこで `bundle install` する。最初にキャッシュの gem が `vendor/bundle` へハードリンクで複製される（seed）。続く `bundle install` は `Gemfile.lock` に足りない gem だけを取得し、このブランチで使わない gem を clean で外す。新しく入った gem はキャッシュへ登録される。
3. `myapp` で `bundle update nokogiri --conservative` する。新しいバージョンだけを取得し、古いバージョンは `myapp` から外れる。新しいバージョンはキャッシュへ登録される。`myapp-feature-a` は古いバージョンを使い続けるので、`bundle check` に影響はない。
4. `git worktree remove ../myapp-feature-a` で作業ディレクトリを消す。`myapp-feature-a` だけが使っていたファイルは、リンク数がキャッシュだけの 1 に戻る。その状態が猶予期間（既定 14 日）を過ぎると、`prune` がキャッシュから消す。

ふだんのコマンドは変わらない。`bundle` ラッパーを入れれば、`bundle install` と打つだけで、この流れが動く（[`bundle` コマンドの置き換え](#bundle-コマンドの置き換え任意)）。

## 仕組み

- リポジトリ単位のキャッシュ（`${XDG_CACHE_HOME:-~/.cache}/bundle-cache/<リポジトリ名>-<チェックサム>`）に、gem の実体を置く。
    - チェックサムは `origin` の URL から作る。そのため、同じリポジトリの worktree も、別々のディレクトリへの clone も、同じキャッシュを使う。URL は、認証情報と、末尾の `.git` を外し、HTTPS と SSH（`git@host:owner/repo`）の違いをそろえてから使う。
    - `origin` がなければ、リポジトリの場所から作る（その場合、別々の clone は別のキャッシュになる）。
    - 同じ名前の別のリポジトリ（別のオーナーの `app` など）とは、URL が違うので混ざらない。
- 各作業ディレクトリの `vendor/bundle` は、キャッシュからハードリンクで複製した実ファイル。ハードリンクは同じファイルに付いた別の名前で、ディスクは共有される。
- `seed` の直後は、キャッシュの全 gem が入る。続く `bundle install` の clean（`BUNDLE_CLEAN=true`）が、その作業ディレクトリに不要な gem を外す。外れるのは作業ディレクトリ側のリンクだけで、キャッシュ側の実体と、ほかの作業ディレクトリは影響を受けない。
- `bundle install` / `bundle update` が成功したら、新しい gem をキャッシュへ反映する（`sync`）。失敗したときは、途中の状態をキャッシュへ入れない。

### 通常の Bundler との違い（見た目）

seed が走った直後の `bundle install`（新しい作業ディレクトリや、`vendor/bundle` を消して入れ直したとき）では、そのブランチで使わない gem が `Removing rails (7.1.5)` のように、まとめて表示される。キャッシュの全部をいったん複製し、clean で不要なものを外しているためで、外れるのはその作業ディレクトリのリンクだけ（キャッシュの実体と、ほかの作業ディレクトリの gem は消えない）。

`vendor/bundle` がすでにあるときは seed を省略するので、2回目以降の `bundle install` の表示は通常の Bundler と同じ。

## 前提

共有するのは、次をすべて満たすときだけ。満たさなければ、`seed` / `sync` を省略し、通常の `bundle` と同じ動作になる（理由を stderr に出す）。

- カレントディレクトリに `Gemfile` がある（プロジェクトのルートで実行する）。`BUNDLE_GEMFILE` が設定されているなら、それがカレントディレクトリの `Gemfile` を指す。
- Bundler が実際に使う `path` 設定が `vendor/bundle` で、`vendor` / `vendor/bundle` が symlink でない。設定は Bundler 自身（`ruby -rbundler`）に読ませる。
- `seed` は、`BUNDLE_CLEAN` が `true`（不要な gem を clean で外すため）。
- キャッシュと作業ディレクトリが、同じファイルシステムにある（違う場合の例: キャッシュの置き場が、別のディスクや tmpfs にある）。
- キャッシュの置き場（`bundle-cache`）が、自分の所有で、symlink でない。

Docker などのコンテナの中では多くの場合、コンテナ用の別の置き場（`BUNDLE_PATH`）を使うので、`path` の条件で共有しない（通常の `bundle` と同じ動作になり、ホストの `vendor/bundle` やキャッシュには書き込まない）。

動作環境: bash、git、ruby（Bundler 同梱）、GNU の `cp` / `stat` / `find`（Linux）。macOS は `cp -Rc`（clonefile）で代替するが、未検証。

## 導入

詳しい手順は [説明ページ](https://rytkmt.github.io/bundle-share/#setup) の「導入の手順」。

1. 前提を確かめる: キャッシュの置き場（既定は `~/.cache`）とプロジェクトが、同じファイルシステムにあること（`stat -c %d ~/.cache <プロジェクト>` の数字が同じ）。
2. スクリプトを置く

    ```sh
    git clone https://github.com/rytkmt/bundle-share.git ~/git/bundle-share
    ln -s ~/git/bundle-share/bundle-share ~/.local/bin/bundle-share
    ln -s ~/git/bundle-share/bundle ~/.local/bin/bundle   # 任意。which -a bundle の1行目がこれになること
    ```

3. Bundler の設定: `bundle config set --global path vendor/bundle` と `bundle config set --global clean true`。
    - `--global`（ユーザー全体の設定）をすすめる。`--local` の設定（`.bundle/config`）は、ふつう git で管理しないので、新しい worktree や clone には入らず、そこでは共有されない。
    - `path` は相対パスなので、`--global` でもプロジェクトごとの `vendor/bundle` になる。
4. 既存の作業ディレクトリを入れ直す: それぞれで `rm -rf vendor/bundle` してから `bundle install`（ラッパーなしなら `bundle-share install`）。1つ目はキャッシュが空なので通常と同じ時間がかかり、2つ目以降は差分だけが入る。入れ直さずに `bundle-share sync` で登録するだけでもよいが、既存の作業ディレクトリどうしの重複は残る。
5. 新しい作業ディレクトリ: `git worktree add` や `git clone` の後、いつもどおり `bundle install` すればよい。`bundle install` が最初にキャッシュから複製（seed）するので、差分だけが入る。
6. 確かめる: `bundle-share cache-dir`（同じリポジトリの作業ディレクトリで、同じ場所になる）、`bundle check`、gem のファイルのリンク数（`stat -c %h ...` が 2 以上）、`bundle-share prune -n`。

やめるときは `~/.local/bin` の2つのリンクを消すだけ（任意で `~/.cache/bundle-cache` も）。`vendor/bundle` はふつうのファイルのまま使える。

## 使い方

```sh
bundle-share seed          # キャッシュから vendor/bundle を作る（既にあれば何もしない）
bundle-share sync          # vendor/bundle の新しい gem を、キャッシュへ反映する
bundle-share install       # seed → bundle install → sync（成功時のみ）→ prune（3時間に1回、バックグラウンド）
bundle-share update rails --conservative   # seed → bundle update ... → sync → prune
bundle-share prune [-n] [--days N]   # 使われなくなって N 日（既定 14）以上の gem を、キャッシュから消す。-n は、対象の表示だけ
bundle-share cache-dir     # このディレクトリが使うキャッシュの場所を表示する
```

`seed`、`sync`、`prune`、`cache-dir`、`help` 以外の引数はすべて `bundle` に渡される。共有の処理（`seed` / `sync`）が失敗しても、`bundle` 自体は必ず実行し、`bundle` の終了コードを返す。

### `bundle` コマンドの置き換え（任意）

`bundle` という名前のラッパー（このリポジトリの `bundle`）を、PATH で本物の `bundle` より前に置くと、`bundle install` / `bundle update`（と、引数なしの `bundle`）が、自動で `bundle-share` 経由になる。普段どおり `bundle install` と打てばよい。

次の場合は本物の `bundle` をそのまま実行する。

- `install` / `update` 以外（`exec`、`check`、`info` など）
- `bundle-share` の内部からの呼び出し（`BUNDLE_SHARE_ACTIVE` が設定されている）
- `BUNDLE_SHARE_DISABLE` が設定されている（一時的に、ラッパーを使わない）
- `bundle-share` が PATH にない、またはカレントディレクトリに `Gemfile` がない

共有してよいか（`path`、`BUNDLE_CLEAN` など）は、`bundle-share` が判定する。

### 作業ディレクトリを作った時点で seed する（任意）

`bundle install` の前に、gem を先に複製しておきたいときは、作った直後に `bundle-share seed` を実行する。

```sh
git worktree add ../myapp-feature-a feature-a
cd ../myapp-feature-a && bundle-share seed
```

worktree を作るツールに、作成後に実行するコマンド（フック）を登録できるなら、そこから `bundle-share seed` を呼んでもよい。

### prune の仕組み

- 「使われている」= キャッシュ以外からの、ハードリンクがある（どれかの作業ディレクトリの `vendor/bundle` にある）。
- 「使われなくなった時期」= リンク数が減った時の `ctime`。猶予期間（既定 14 日）を過ぎたものだけを消す。
- 作業ディレクトリをすべて消すと、そのリポジトリのキャッシュはどこからも使われなくなる（`origin` のないリポジトリは、移動や改名でも、キャッシュの名前が変わる）。prune はこうした「中のどのファイルにも、キャッシュ以外からのリンクがなく、猶予期間を過ぎた」キャッシュも、まるごと消す。
- 自動実行は、`install` / `update` などの後に、バックグラウンドで、3時間に1回まで。結果は `bundle-cache/.state/<キャッシュの名前>.prune.log` に1行残る。
- 環境変数: `BUNDLE_SHARE_PRUNE_DAYS`（猶予日数）、`BUNDLE_SHARE_PRUNE_MINUTES`（自動実行の間隔。分）。どちらも 9 桁までの整数（`08` などの先頭のゼロは、10 進数として読む）。日数が不正なら `prune` はエラーで止まる。間隔が不正なら、警告を出して既定の 180 分を使う。
- `seed`、`sync`、`prune` は、キャッシュ単位のロック（`bundle-cache/.state/<キャッシュの名前>.lock`）を共有する。`prune` は、ロックが取れなければ何もしない。

## 作者の環境での実測

1 つの環境（Linux、Ruby 3.4、gem 約 340 個の Rails アプリ。キャッシュと作業ディレクトリは同じ ext4）での測定。環境や gem の数で変わる。

| 操作 | 結果 |
|---|---|
| キャッシュに全 gem がある状態の `bundle-share install`（seed 済み） | 約 1 秒（キャッシュなしでは約 3 分） |
| `bundle-share update <gem> --conservative` | 新しい gem の取得とインストールだけが走る。`Gemfile.lock` の差分は、対象のものだけ |
| ほかの作業ディレクトリの `bundle check` | 影響なし |
| 手元の 17 の作業ディレクトリ（Rails アプリと gem のライブラリ。git の gem を含む）で、`vendor/bundle` を消して `bundle-share install` し直す | すべて成功（1〜56 秒） |

## テスト

```sh
tests/test_bundle_share.sh
```

gem の取得やネットワークは使わず、偽の `bundle`（install で gem を作り、clean の代わりに不要な gem を外す）で、キャッシュの名前（worktree、別々の clone、URL の形の違い）/ seed / sync / clean との組み合わせ / 失敗時の扱い / 共有しない条件 / prune / ロック / ラッパーの振り分け / 名前の無害化を確かめる。Bundler の設定の読み取りには本物の ruby を使う。Linux で動く。

## セキュリティ

- キャッシュの置き場（`bundle-cache`）は、自分の所有で、symlink でないことを確かめてから、権限を `700` にする。条件を満たさなければ、共有しない。ほかのユーザーがキャッシュに gem を差し込めないようにするため。
- キャッシュの名前に使うリポジトリ名は、英数字と `. _ -` 以外を `_` に置き換え、`.` で始まる名前には `_` を前に付ける（`..` などによるパスの逸脱を防ぐ）。`origin` の URL はチェックサムにだけ使い、キャッシュの名前や出力には含めない（URL にトークンが含まれていても、外に出ない）。
- `prune` が消すのは、実体（symlink をたどった先）がキャッシュの中にある、symlink でないディレクトリだけ。日数が整数でなければ、`prune` はエラーで止まる。
- 外部への通信はしない（gem の取得は `bundle` 自身が行う）。外から来た値を、`eval` などで実行しない。
- ハードリンクの性質上、ある作業ディレクトリの `vendor/bundle` の中のファイルを書き換えると、同じリポジトリの、ほかの作業ディレクトリとキャッシュにも反映される。信頼できないコードに、`vendor/bundle` への書き込みを許す環境（サンドボックスなど）では、この点を踏まえて使う。

## 注意と既知の制限

- 共有の対象は、Bundler の `path` が `vendor/bundle` のプロジェクトだけ。`.vendor/bundle` のような別の名前や、プロジェクトの外の共通の置き場（`BUNDLE_PATH` を絶対パスにした場合など）では、共有せず、通常の `bundle` と同じ動作になる。環境変数の `BUNDLE_PATH` は設定ファイルより優先されるので、設定していないか確かめる（`bundle config get path`）。`vendor/bundle` 以外に対応するには、スクリプトの書き換えが要る。
- 作業ディレクトリ内の gem のファイルを直接編集すると（デバッグ用に `puts` を足す、など）、共有先にも影響する。gem のコードを試しに直すときは、Gemfile の `path:` で、別の作業ディレクトリを指す。
- git の gem のキャッシュ（`cache/bundler/git/` の bare リポジトリ）も、ハードリンクで共有される。git が直接書き換えるファイル（`FETCH_HEAD` など）は、作業ディレクトリ間で共有される。git の更新の多くは、新しいファイルへの置き換えなので、共有は外れる。`prune` の対象外。
- フォークなど `origin` が別の URL を指す clone は同じプロジェクトでも別のキャッシュになる。
- ハードリンクを作れないファイル（bind mount 越しなど）は、コピーで補う。その分は共有されず、キャッシュ側のファイルは「未使用」とみなされて、猶予期間の後に `prune` で消える（作業ディレクトリ側は、自分のコピーを使い続けるので、影響しない）。
- `prune` は、ハードリンク数と `ctime` で判定するため、GNU の `cp`（ハードリンク方式）でのみ動く。macOS（`cp -Rc` のクローン方式。未検証）では、未対応のメッセージを出して終了する。
- ロックは `mkdir` による。60 分以上前のロックは残骸とみなして外す。2 つのプロセスが同時に残骸を外すと、まれに、ロックが二重に取れることがある。
- 既存のファイルを上書きしない複製には、GNU cp の `--update=none`（9.2 以降）を使い、このオプションがない cp では `-n` を使う。

## ライセンス

[MIT](LICENSE)
