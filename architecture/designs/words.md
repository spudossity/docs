# Design: Words

- **Status:** Draft
- **Parent Feature issue:** [spudossity/.github#69](https://github.com/spudossity/.github/issues/69)
- **Conformance sign-off:** pending

## Context and goals

Justin wants an offline five-letter guessing game with enough words to avoid repeats for a long time. The game id is `words`, the display name is **Words**, and the route is `/games/words/`. Do not use the NYT trademark "Wordle" in the UI, routes, ids or storage keys. No NYT word lists.

Unlimited play only. No daily mode, hard mode, accounts or backend. Shared PWA, service worker, update banner, deployment and removal behavior stay as described in [games.md](games.md) (`4, `5, Updates, Removal).

Inspected against spudossity/games main `58614910f34fdcb26c2ac27d09aeb88026409a17`.

## Integration with the existing app

- Add one entry to `hub/games.json`: `{"id":"words","name":"Words","path":"/games/words/","icon":"/games/words/icon.svg","description":"Guess the five-letter word in six tries."}`. `renderTiles` in `hub/src/hub.ts` renders it. Add a read-only played count to this tile from `words:progress`, showing `0 played` when missing or invalid. The hub must not import the Words bundle.
- `scripts/build.ts` builds each catalog entry into the same `dist`, and the existing `Dockerfile` and release workflow ship one image and one release. `precacheList` includes every emitted file and every directory URL. `hub/sw.ts` caches the whole list in `games-<version>`. Opening the hub once and waiting for offline readiness therefore caches Words, including word lists the player has never opened. No change to `hub/sw.ts`.
- `scripts/nginx-redirects.mjs` already generates `/games/words` → `/games/words/` from the catalog. Hash routes need no nginx rule.
- Like Sudoku, render a footer element with `id="version"`; `hub/src/pwa.ts` fills in the running version and the build injects the manifest and `/games/pwa.js`. Save on the `games:before-update` event. Updates use the existing banner.
- No gitops change (inferred): the existing image contains every catalogued game. `spudossity/gitops` `scripts/test_games_footprint.py` allows only the listed shared games paths, and needs nothing new.

## Word lists

| Use | Source and pin |
| --- | --- |
| Answers | SCOWL `2020.12.07`, [archive](https://downloads.sourceforge.net/wordlist/scowl-2020.12.07.tar.gz), SHA-256 `5587667caa20c4891390c2d42dbb4d5c4c3f41bee77af1457ece3ba23fb859cc` |
| Guesses | ENABLE, [dolph/dictionary enable1.txt](https://github.com/dolph/dictionary/blob/233d25a56b9ac8bef906916ccf091a976995cce0/enable1.txt) at commit `233d25a56b9ac8bef906916ccf091a976995cce0`, SHA-256 `3f16130220645692ed49c7134e24a18504c2ca55b3c012f7290e3e77c63b1a89` |

Licenses, from the archive's `Copyright` file ([SCOWL copyright at tag rel-2020.12.07](https://github.com/en-wl/wordlist/blob/rel-2020.12.07/scowl/Copyright)):

- SCOWL: "Permission to use, copy, modify, distribute and sell these word lists, the associated scripts, the output created from the scripts, and its documentation for any purpose is hereby granted without fee, provided that the above copyright notice appears in all copies and that both that copyright notice and this permission notice appear in supporting documentation."
- ENABLE is public domain: "The ENABLE master word list, WORD.LST, is herewith formally released into the Public Domain. Anyone is free to use it or distribute it in any manner they see fit." The same notice asks game designers to credit ENABLE and not restrict redistribution of that list. The GitHub mirror itself has no license file; the SCOWL notice is the license evidence.

Ship the complete SCOWL `Copyright` file plus ENABLE credit as `games/words/public/licenses.txt`, noting that the lists were filtered and reordered. The SCOWL file also contains the WordNet and Ispell notices. Link the license file from the Words footer.

### Generation

Commit `games/words/scripts/generate.py` (Python 3.13 standard library). It pins the URLs and SHA-256 values above, downloads the sources or reads local copies passed as arguments, and fails before writing if a checksum differs. Decode SCOWL as Latin-1. Normal builds and tests use committed output and never download dictionaries.

1. Read only `final/english-words.N` and `final/american-words.N` for `N ≤ 50`. Do not read the separate proper-name, abbreviation or uppercase files.
2. Keep only lines matching `^[a-z]{5}$`, without lowercasing. This drops capitalized proper nouns and abbreviations.
3. Remove a word ending in `s`, unless it ends in `ss`, if any of these is present in the selected SCOWL words or ENABLE: the word without its final `s`, without final `es` (when it ends in `es`), or with final `ies` replaced by `y` (when it ends in `ies`). This also removes some verb forms. Keep endings whose base is not a word, such as `focus`.
4. Remove answers listed in the hand-maintained `games/words/scripts/deny.txt`. The measurement used: `bitch boobs boner cocks dykes fanny fucks horny kikes nazis negro nigga penis pricks prick rapes semen shits shite sluts sperm twats vulva whore anus arses cunts turds dildo wanks wanky gooks spics chink`. The deny list affects answers only.
5. Sort remaining words and shuffle once with `random.Random(20270102)`. Assign `W-0001` to the first word, and so on.
6. Guesses are the sorted union of ENABLE entries matching `^[a-z]{5}$` and all answers.
7. On later runs, preserve every existing answer and its id, including answers later added to the deny list. Sort and shuffle only new answers with the same seed, then append them. Append the same new mappings to the snapshot. Never rewrite or remove old snapshot entries.

### Measurements (measured on the box)

Compact UTF-8 JSON; gzip level 9. Answers are an array of `{id, word}`; guesses are an array of strings.

| SCOWL size | Answers | Guesses | Answers raw / gzip, bytes | Guesses raw / gzip, bytes | Total raw / gzip, bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| ≤35 | 2,291 | 8,645 | 71,022 / 14,352 | 69,161 / 22,782 | 140,183 / 37,134 |
| **≤50 (chosen)** | **3,013** | **8,666** | **93,404 / 18,813** | **69,329 / 22,848** | **162,733 / 41,661** |

At ≤50, SCOWL starts with 4,443 five-letter lowercase words; 1,418 are removed as plurals and 12 more as offensive words. ENABLE alone has 8,636 five-letter words; the guess list adds 30 answers missing from ENABLE. Both sizes exceed 2,000 answers. Choose ≤50 because 722 more words cost only 4,527 additional gzip bytes.

| Practice | Days before a repeat with 3,013 answers |
| --- | --- |
| 1 game/day | 3,013 days (about 8.3 years) |
| 5 games/day | 602.6 days |
| 10 games/day | 301.3 days |

The repeat becomes necessary on game 3,014. These figures assume each selected word is finished and ignore voluntary replays by id.
## Modules

Mirror `games/sudoku/` (`src/types.ts`, `bank.ts`, `storage.ts`, `game.ts`, `ui.ts`, `main.ts`, `puzzles/bank.snapshot.json` and `tests/`):

| Path under `games/words/` | Owns |
| --- | --- |
| `index.html`, `public/icon.svg`, `public/licenses.txt` | Page shell, hub icon, license notices |
| `scripts/generate.py`, `scripts/deny.txt` | Reproducible word generation |
| `src/answers.json`, `src/guesses.json` | Frozen answers and valid guesses |
| `tests/words.snapshot.json` | Append-only id snapshot; not shipped |
| `src/types.ts`, `src/bank.ts` | Types, loading and validating both lists, id parsing, next-word selection |
| `src/game.ts` | Pure scoring and transitions |
| `src/storage.ts` | Persistence and derived statistics |
| `src/main.ts`, `src/ui.ts`, `src/words.css` | Hash routing, grid, keyboard, results and settings |
| `tests/bank.test.ts`, `tests/game.test.ts`, `tests/storage.test.ts` | Unit tests |

Existing `tsconfig.json` and `vitest.config.ts` already include these paths. Load both word lists once at startup as same-origin static files through Vite `?url` imports. Vite emits them into `/games/words/assets/`, where `nginx/nginx.conf` serves hashed files as immutable. Do not bundle their contents into JavaScript.

## Contracts

```ts
export type Letter =
  | "a" | "b" | "c" | "d" | "e" | "f" | "g" | "h" | "i" | "j" | "k" | "l" | "m"
  | "n" | "o" | "p" | "q" | "r" | "s" | "t" | "u" | "v" | "w" | "x" | "y" | "z";
export type Word = readonly [Letter, Letter, Letter, Letter, Letter];
export type Mark = "correct" | "present" | "absent";
export type Marks = readonly [Mark, Mark, Mark, Mark, Mark];
export type WordId = string & { readonly __brand: "WordId" };

export interface AnswerEntry { readonly id: string; readonly word: string }

export interface WordBank {
  readonly answers: readonly { readonly id: WordId; readonly word: Word }[];
  readonly guesses: ReadonlySet<string>;
  parseWordId(input: string): WordId | null;
}

export function score(guess: Word, answer: Word): Marks;

export type GameState =
  | { readonly status: "playing"; readonly guesses: readonly Word[] }
  | { readonly status: "won" | "lost"; readonly guesses: readonly Word[] };

export type SubmitResult =
  | { readonly ok: true; readonly state: GameState }
  | { readonly ok: false; readonly state: GameState; readonly reason: "too-short" | "invalid" | "finished" };

export function submit(state: GameState, input: string, answer: Word, valid: ReadonlySet<string>): SubmitResult;

export type Attempt = {
  readonly result: "won" | "lost";
  readonly guesses: 1 | 2 | 3 | 4 | 5 | 6 | null; // null when lost
  readonly startedAt: string;  // ISO 8601
  readonly finishedAt: string; // ISO 8601
  readonly label?: string;
};
export interface PlayedEntry {
  readonly attempts: readonly [Attempt, ...Attempt[]]; // [0] is the first attempt; at most 50
}
// words:progress
export interface WordsProgressV1 {
  readonly schemaVersion: 1;
  readonly played: Readonly<Record<string, PlayedEntry>>;
}
// words:game:<id>: the single in-progress attempt for this word
export interface WordsGameV1 {
  readonly schemaVersion: 1;
  readonly startedAt: string; // ISO 8601
  readonly guesses: readonly string[];
}
// words:settings
export interface WordsSettingsV1 {
  readonly schemaVersion: 1;
  readonly colorblind: boolean;
}
```


JSON stores each word and guess as a five-character lowercase string; the loader converts and validates it into the tuple types above.

### IDs and navigation

`W-####` is the one-based position in the frozen shuffled answer list: array index 0 is `W-0001`. Use four digits, then five or more after `W-9999` (`W-10000`). The shuffle hides alphabetical position; it does not hide the answers, which are in the downloaded static file. Ids are append-only and never removed or reused.

`parseWordId(input): WordId | null`, exposed by the loaded bank because it needs the word list, trims and uppercases the input, requires `^W-(?:[0-9]{4}|[1-9][0-9]{4,})$`, and requires that the id exists. This follows `parsePuzzleId` in `games/sudoku/src/bank.ts`.

- `/games/words/` and `/games/words/#/` show the home screen: **Play**, Play by ID, statistics and the colorblind setting.
- `/games/words/#/play/<id>` opens that word. Show the canonical id during play and on the result screen.
- An invalid Play by ID input shows an inline error beside the input and does not navigate. An invalid play URL shows the same error and a link home.

### Selection and replays

Unlimited mode. **Play** and **Next word** choose uniformly at random among answers with no entry in `words:progress`. If the chosen answer has an unfinished saved game, resume it. Once every answer has been completed at least once, choose the least recently played answer by derived `lastPlayedAt` (`attempts[attempts.length − 1].finishedAt`); break ties by the lowest numeric id. In both cases exclude the current word when another word exists. A word counts as played only when finished. If the least recently played word has an unfinished replay, resume that replay.

Two people can play the same word on one device and compare their attempts. A finished word's result screen shows **Play again**. Clicking **Play again**, or entering a played word in Play by ID, starts a fresh board with the same answer and resets the keyboard marks. At most one attempt per word can be in progress: opening that word again, through Play by ID, its URL or a reload, resumes the existing attempt. Opening or reloading `/games/words/#/play/<id>` when no attempt is in progress starts a new attempt.

While any attempt is in progress, its history shows only previous attempt numbers, labels and guess counts. Remove the previous grid, keyboard marks and answer from the page, including hidden elements and accessibility labels. Reveal the answer only when the current attempt ends.

Each retained attempt has an optional **"Who played?"** text input on the result screen, editable afterwards. Trim the label, keep at most 12 characters, omit an empty label, and render labels as plain text with `textContent`. The result screen and the replay view list attempts oldest first, for example **#1 Dad 4, #2 Cam X**, where X means a loss. Keep the first attempt and the latest 49, dropping the oldest non-first attempt when a 51st is added.

### Scoring and state

Pass 1: mark every exact positional match `correct`, and count the remaining letters of the answer. Pass 2: scan the guess left to right; for each unmatched position, mark `present` and decrement that letter's count if any remain, otherwise mark `absent`.

- `score("paper", "apple")` = `[present, present, correct, present, absent]`
- `score("crane", "crane")` = `[correct, correct, correct, correct, correct]`
- `score("eerie", "crane")` = `[absent, absent, present, absent, correct]`

A game allows six guesses. An exact match wins immediately. Six submitted guesses without a match lose and reveal the answer. An input shorter than five letters or longer than five letters, or not lowercase `a`–`z`, or absent from the guesses list, is invalid: shake the current row and show "Enter five letters." or "Not in word list." It consumes no row. Finished games ignore further input.

### Storage and statistics

Follow `games/sudoku/src/storage.ts`: all keys use the `words:` prefix, and corrupt or newer records are read-only. Missing progress means no games; missing settings means `colorblind: false`. Storage is new at `schemaVersion: 1` and needs no migration. Save when an attempt starts and after every submitted guess, and again on `games:before-update`. Unsubmitted letters stay in memory only.

When an attempt finishes, append its `Attempt` to `words:progress.played[id].attempts`, then remove `words:game:<id>`. If writing progress fails, keep the in-progress game so the completion can be retried. At startup, if a `words:game:<id>` has the same `startedAt` as an attempt already recorded for that word, remove that stale in-progress game instead of recording it again. Derive `firstPlayedAt = attempts[0].finishedAt` and `lastPlayedAt = attempts[attempts.length − 1].finishedAt`.

Derive statistics; do not store them:
- Played = number of entries in `words:progress.played`. Win % = first-attempt wins / played, or 0 when played is 0.
- Guess distribution counts first-attempt wins for 1 through 6 guesses.
- Streaks use consecutive first-attempt wins ordered by `firstPlayedAt`; equal timestamps are ordered by numeric id. A loss resets the streak. Current streak is the trailing run of wins; max streak is the longest run.
- Only `attempts[0]` of each word counts toward these statistics. A word is solved if `attempts[0].result === "won"`. If the first attempt was lost and a later attempt won, show **"Solved on replay"** as an informational badge on the result screen only; it does not count as a solve.
- Replays and unfinished games do not change these statistics.

Removing Words follows games.md Removal (a); `purgeRemovedGames` in `hub/src/hub.ts` deletes the `words:` prefix.

## UI and layout

Show a 6×5 grid and an on-screen QWERTY keyboard with **Enter** and **Backspace**. Physical letters, Enter and Backspace do the same. Ignore the physical game shortcuts while focus is in the Play by ID input or any other editable field, and ignore shortcuts using Ctrl, Meta or Alt.

Each keyboard key takes the best mark seen for that letter in the current game: `correct` > `present` > `absent`.

| Mark | Default background / text | Colorblind background / text |
| --- | --- | --- |
| correct | green `#237a36` / `#ffffff` (5.37:1) | orange `#ff9f1c` / `#000000` (10.23:1) |
| present | yellow `#f2cc3d` / `#111111` (12.12:1) | blue `#56b4e9` / `#000000` (9.10:1) |
| absent | gray `#5f6368` / `#ffffff` (6.05:1) | gray `#333333` / `#ffffff` (12.63:1) |

Revealed tiles and marked keys have an `aria-label` naming the letter and mark, for example "P, correct position", "P, present elsewhere" or "P, absent". In colorblind mode, also show a small visible symbol on revealed tiles: ✓ for correct and • for present, so the distinction does not rely only on color. Announce invalid guesses and results through a live region. Use external stylesheets only.

With 8 px side padding and 4 px between keys, the ten-key top row gives keys of width `(width − 16 − 36) / 10`: **32.3 px at 375 px**, 26.8 px at 320 px and 37.8 px at 430 px. Ten 44 px keys would need 440 px before gaps, so key width cannot reach 44 px on these phones. Every on-screen key is at least 44 px tall. Use the same honest tradeoff as Sudoku AC10.  With five tiles and 5 px gaps, tiles are `min(72 px, (available width − 20) / 5)` square: 56.8 px at 320 px, 67.8 px at 375 px and 72 px at 430 px, assuming 8 px side padding.

Use `viewport-fit=cover` and pad the page by `env(safe-area-inset-*)` on all four sides, with at least 8 px on the left and right. No horizontal overflow from 320 to 430 px. Vertical scrolling is allowed in landscape and on short screens. Reveal tiles with a short animation; disable reveal and shake motion when `prefers-reduced-motion: reduce`, showing the final state immediately.

## Security

The existing CSP in `nginx/headers.conf` is enough:

```text
default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'
```

`default-src 'self'` covers scripts, styles, images and fetch connections. Use no inline scripts, inline styles or event-handler attributes. The only game data requests are the two same-origin word-list fetches at startup, served from the service worker cache after installation. Guessing, selection and statistics make no requests. There is no external service, analytics or secret. Validate stored JSON before use and render text with `textContent`.

## Cost

| Added item | Image / decoded bytes | Gzip transfer bytes |
| --- | ---: | ---: |
| `answers.json` (measured) | 93,404 | 18,813 |
| `guesses.json` (measured) | 69,329 | 22,848 |
| SCOWL copyright notices (measured, before adding ENABLE credit) | 11,758 | 4,514 |
| **Measured data and notices** | **174,491** | **46,175** |

Measured: the lists and notices add 174,491 bytes to the image filesystem and 46,175 gzip bytes transferred on first install. The service worker precaches all of these on the first install, even if the player only opens the hub, and downloads them again for each app update because the whole release is recached. Gzip was measured with Python level 9; nginx uses level 1 by default, so actual transfer can be somewhat larger.

The UI JavaScript, CSS, icon and HTML do not exist yet, so their final bytes are not measured. Set a budget of 40,000 raw bytes for all additional Words UI assets combined, which puts the target below about 215,000 raw bytes in total. The service worker caches the index HTML twice, once as `/games/words/` and once as `/games/words/index.html`. The snapshot and generator are not shipped. r2 records the final raw and gzip totals in its PR description. Infer no meaningful change to cluster resources: files are static, shared across users, and add no disk or service.

## Build plan

| Row | Repo / PR | Scope | Depends on |
| --- | --- | --- | --- |
| r1 | games, one PR | Word-list generation script and lists, ids, snapshot, scoring, parsing, state, attempt history, replay storage, labels and statistics, with unit tests (W1–W9, W20, W22–W23, W26 unit test, W27) | — |
| r2 | games, one PR | UI, history and replay view, hub entry and played count, routes, service-worker precache and e2e including offline (W10–W19, W21, W24–W25, W26 e2e, W28–W29) | r1 |

`checkCatalogFolders` in `hub/src/catalog.ts` fails the build when `games/words/` exists without a catalog entry. Keep that check and stack the PRs: r1 targets `main` and stays open; r2 branches from r1 and targets the r1 branch. So that r1 also builds, r1 adds the final catalog entry and a minimal `games/words/index.html` shell; r2 replaces the shell with the full UI and connects the hub count. Lead Engineer merges r2 into the r1 branch, then merges the combined r1 branch into `main` after the combined CI passes. Only the combined change is released. Do not merge or release r1 by itself into `main`.

## Acceptance criteria

All paths are in `spudossity/games`. Unit tests are Vitest; e2e tests are Playwright. Words is game id `words`, display name **Words**, route `/games/words/`.

| # | Criterion | Test |
| --- | --- | --- |
| W1 | `games/words/scripts/generate.py` reproducibly generates the committed lists from SCOWL 2020.12.07 and ENABLE at commit `233d25a56b9ac8bef906916ccf091a976995cce0`, verifying the pinned SHA-256 of each source and failing on a mismatch. Use SCOWL English and American word files of size ≤50. Initial output contains 3,013 unique answers and 8,666 unique guesses. Every answer and guess matches `^[a-z]{5}$`, and every answer is a valid guess. Answers exclude words listed in `games/words/scripts/deny.txt` and exclude regular plurals such as `books` and `boxes`; `focus`, `dress` and `apple` are present in the initial answer set. `games/words/public/licenses.txt` contains the SCOWL copyright notices and ENABLE public-domain credit. Running the generator twice on the same local source fixtures produces identical output. | `games/words/tests/bank.test.ts`: `W1 word lists and licenses` |
| W2 | Ids are one-based positions in the frozen answer list: `W-0001`, `W-0002`, …, using at least four digits and more when needed. Initial order is not alphabetical. `games/words/tests/words.snapshot.json` maps every committed id to its word. Every snapshot id remains in `games/words/src/answers.json` with the same word, and every answer appears in the snapshot. Regenerating preserves existing mappings and appends new words after the last id with new ids; a removed or changed snapshot word is reported as a violation. Ids are never removed or reused. | `games/words/tests/bank.test.ts`: `W2 word ids are append-only` |
| W3 | `parseWordId` returns the canonical id for an existing id, including input with surrounding whitespace and lowercase letters: `"  w-0001  "` → `W-0001`. It returns null for `""`, `W-1`, `W-0000`, `W-00001`, `W-3014`, `X-0001`, `W-00A1` and `W-0001x` against the initial 3,013-answer bank. | `games/words/tests/bank.test.ts`: `W3 parse word ids` |
| W4 | Scoring marks all exact positional matches first, then matches remaining letters left to right against the answer letters not consumed by exact matches. Expected arguments are `score(guess, answer)`; C = correct, P = present, A = absent. `paper` / `apple` → `[P,P,C,P,A]`; `eerie` / `crane` → `[A,A,P,A,C]`; `apple` / `apple` → `[C,C,C,C,C]`; `babes` / `abbey` → `[P,P,C,C,A]`; `eerie` / `level` → `[P,C,A,A,A]`. | `games/words/tests/game.test.ts`: `W4 score duplicate letters in two passes` |
| W5 | A new game is `playing` with no guesses. Submitting the answer wins immediately. Six valid nonmatching guesses lose. Submitting `app`, an unknown five-letter string `zzzzz`, or a six-letter string returns an error and leaves state unchanged. Submitting after a win or loss leaves state unchanged. | `games/words/tests/game.test.ts`: `W5 game state and invalid guesses` |
| W6 | Next-word selection chooses only among answers absent from completed progress, excluding the current word if another exists. A fixed random source controls the test. When all answers have been completed, it chooses the earliest `lastPlayedAt`, breaking ties by lowest numeric id. There is no daily mode or hard mode. | `games/words/tests/bank.test.ts`: `W6 next word selection` |
| W7 | Storage uses schema version 1 and writes `words:progress` as `{schemaVersion:1, played:{...}}`, where each played word is `{attempts:[...]}` and each attempt has `result`, `guesses`, `startedAt`, `finishedAt` and optional `label`. Finishing a word stores its first attempt and removes `words:game:<id>`. Finishing a replay appends another attempt and leaves `attempts[0]` unchanged. Derived first-played and last-played times are the `finishedAt` of the first and last attempts respectively. If writing progress fails, the in-progress game remains available and no attempt is lost. If progress was written but the app stopped before removing the in-progress game, the next startup removes that game without recording a duplicate. Corrupt or newer-version records are not overwritten. | `games/words/tests/storage.test.ts`: `W7 progress and replay persistence` |
| W8 | Statistics are derived from `words:progress` and never stored separately. Empty progress gives played 0, win rate 0, current streak 0, max streak 0 and six zero distribution buckets. First plays ordered by `firstPlayedAt` of won in 3, won in 4, lost, won in 3 give played 4, win rate 75%, current streak 1, max streak 2, and distribution 1:0, 2:0, 3:2, 4:1, 5:0, 6:0. Replaying the first word and losing does not change these statistics. | `games/words/tests/storage.test.ts`: `W8 derived statistics` |
| W9 | Starting an attempt and every submitted guess save `words:game:<id>` as `{schemaVersion:1, startedAt, guesses: string[]}`, containing only the in-progress attempt. Settings default to `{schemaVersion:1,colorblind:false}` under `words:settings`. Reading saved games and settings returns the saved values. The `games:before-update` event saves the current game. After submitting one guess, reloading restores the same id and submitted guess. Accepting an update to a newer release of the app preserves that unfinished game, completed progress, statistics and colorblind setting, including after the app goes offline again. The update test serves two builds of the actual Words game from one origin with different versions. | `games/words/tests/storage.test.ts`: `W9 saved game and settings`; `e2e/words.spec.ts`: `W9 persistence across reload and app update` |
| W10 | The hub at `/games/` shows a **Words** tile linking to `/games/words/`, displaying the number of distinct completed words, starting at `0 played` and showing `1 played` after one completed word. The game and hub show no "Wordle" text, and neither route nor storage keys use that name. The Words footer shows the running app version in the element with id `version` and links to the license notices. | `e2e/words.spec.ts`: `W10 hub entry and naming` |
| W11 | Opening `/games/words/#/play/W-0001` directly shows that id and its 6×5 grid. The id is also visible on the result screen after winning or losing. Entering `w-0002` in Play by ID opens `/games/words/#/play/W-0002`. Entering `W-9999` shows an inline error next to the input and leaves the current game unchanged. An invalid direct play URL shows an error and a link to Words home. | `e2e/words.spec.ts`: `W11 play by id and routing` |
| W12 | Both the on-screen QWERTY keyboard and the physical keyboard can enter letters, delete with Backspace and submit with Enter. Each keyboard key displays the best mark for that letter, with correct taking precedence over present and present over absent. Typing letters, Enter and Backspace while the Play by ID input is focused affects only that input. Ctrl, Meta and Alt shortcuts do not add letters. | `e2e/words.spec.ts`: `W12 on-screen and physical keyboard` |
| W13 | Submitting fewer than five letters shows "Enter five letters."; submitting a five-letter word absent from the guess list shows "Not in word list." The current row shakes, and neither action consumes a row or changes submitted guesses. An exact answer shows the win; six valid incorrect guesses show the loss and reveal the answer. **Next word** opens a different word not yet completed. | `e2e/words.spec.ts`: `W13 invalid guesses and results` |
| W14 | Default revealed tiles are green `#237a36` for correct, yellow `#f2cc3d` for present and gray `#5f6368` for absent. Enabling the colorblind setting changes existing and new tiles and marked keys to orange `#ff9f1c`, blue `#56b4e9` and dark gray `#333333` respectively, and adds ✓ to correct tiles and • to present tiles. Each revealed tile and marked key has an accessible label containing its letter and whether it is correct, present elsewhere or absent. The setting persists after reload. | `e2e/words.spec.ts`: `W14 colors and colorblind mode` |
| W15 | At viewport widths 320, 375 and 430 px in Chromium and WebKit, the page has no horizontal overflow during play and on the result screen. Tiles are square and equal in width, using `min(72 px, (available width − 20) / 5)`. All 28 on-screen keys are at least 44 px tall. With 8 px side padding and 4 px key gaps, top-row keys are at least 26.5 px wide at 320 px and 32 px wide at 375 px; ten 44 px-wide keys cannot fit at 375 px. The viewport meta includes `viewport-fit=cover`, and the game stylesheet applies `env(safe-area-inset-top)`, `env(safe-area-inset-right)`, `env(safe-area-inset-bottom)` and `env(safe-area-inset-left)` as page padding. | `e2e/words.spec.ts`: `W15 mobile layout and safe areas` |
| W16 | Submitting a guess animates the reveal when no reduced-motion preference exists. With `prefers-reduced-motion: reduce`, revealing a guess and rejecting an invalid guess show no animation or transition, and the final marks or error message appear immediately. | `e2e/words.spec.ts`: `W16 reduced motion` |
| W17 | The build emits `/games/words/index.html`, the Words icon, license notices, JavaScript, CSS and both word-list files, and the service worker precache list contains every one of them plus `/games/words/`. The snapshot and generator are absent from `dist`. `/games/words/licenses.txt` contains the SCOWL and ENABLE notices. | `tests/words-build.test.ts`: `W17 words files are precached` |
| W18 | Visit only `/games/` online, wait until the service worker controls the page and offline installation is complete, then switch the browser context offline to simulate airplane mode. Open Words from the hub, start a new game and finish it, open another word by id and play it, view statistics, and reload `/games/words/#/play/W-0001` successfully. All actions work without ever opening Words online. | `e2e/words.spec.ts`: `W18 fully offline after first install` |
| W19 | Words pages and played games produce no CSP violations under `default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'`. Built HTML contains no inline scripts. The game loads its two word lists as separate same-origin JSON files. No request goes to another origin, and no game request is made while entering or submitting guesses or opening statistics. | `e2e/words.spec.ts`: `W19 CSP and no runtime network` |
| W20 | **r1.** For a word whose answer is `apple`, finish one attempt and start a replay. The new in-progress record under `words:game:<id>` has a new `startedAt` and `guesses: []`, and the same word id still maps to `apple`. Requesting another replay while that attempt is in progress returns the existing attempt unchanged, so only one `words:game:<id>` exists. | `games/words/tests/storage.test.ts`: `W20 replay starts a fresh attempt` |
| W21 | **r2.** Finish `W-0001`. Its result screen shows **Play again**; clicking it shows an empty 6×5 grid and an uncolored keyboard for `W-0001`. Finish that replay, then enter `W-0001` in Play by ID: another empty board for the same word opens. Submit a guess, leave for Words home, and enter `W-0001` again: the unfinished replay resumes with that guess, and storage still contains only one `words:game:W-0001`. | `e2e/words.spec.ts`: `W21 play again and play by id` |
| W22 | **r1.** Finish a first attempt by winning in 3 guesses, a replay by losing after 6 guesses, and another replay by winning in 5 guesses. `words:progress.played[id].attempts` contains three appended attempts in that order: `won` with `guesses: 3`, `lost` with `guesses: null`, and `won` with `guesses: 5`. Each stores the ISO `startedAt` of its in-progress attempt and its ISO completion time as `finishedAt`. After each completion, `words:game:<id>` is removed. | `games/words/tests/storage.test.ts`: `W22 append completed attempts` |
| W23 | **r1.** Statistics use only `attempts[0]` for each word. With one word first won in 3 guesses and another first lost, replay both words, winning one replay and losing another, and repeat with the opposite replay results. Played count, win percentage, current streak, maximum streak, guess distribution and solved status remain identical: 2 played, 50% wins, current streak 0, maximum streak 1, and one win in the 3-guess bucket. Ordering first attempts by `attempts[0].finishedAt` and next-word selection by the last attempt's `finishedAt` are derived without storing those fields. | `games/words/tests/storage.test.ts`: `W23 replays do not change statistics` |
| W24 | **r2.** Play `W-0001` and win in 4 guesses, labeling the attempt `Dad`. Play again and lose, labeling the attempt `Cam`. The result screen lists **#1 Dad 4, #2 Cam X**, oldest first. Start another replay: the replay view lists the same history in the same order. Finish that replay and edit the first attempt's label on the result screen; the edited label remains after reloading and opening `W-0001`. | `e2e/words.spec.ts`: `W24 attempt history and labels` |
| W25 | **r2.** Finish a word once by winning and once by losing, using distinct guesses. Start a replay with **Play again**, and in another case start one through Play by ID. During the replay, and after reloading it, the rendered page, hidden elements and accessibility labels contain neither the answer nor any earlier attempt's guess rows, and the keyboard has no marks until the current attempt submits a guess. The history may show attempt numbers, labels and guess counts. Winning or losing the current attempt then reveals the answer. | `e2e/words.spec.ts`: `W25 replay hides previous attempts` |
| W26 | **r1 and r2.** The result screen has an optional **Who played?** text input for each retained attempt, and an attempt can remain unlabeled. Entering `   <b>Cam</b>XYZ   ` and saving stores `<b>Cam</b>XY`: trim surrounding whitespace, then keep the first 12 characters. The history renders that value literally as text, with no `b` element created. Clearing a label and saving removes the optional `label`. Physical typing in a label input does not enter letters on the game board. | `games/words/tests/storage.test.ts`: `W26 normalize attempt labels`; `e2e/words.spec.ts`: `W26 render attempt labels as text` |
| W27 | **r1.** Complete 51 attempts for one word, numbering them 1 through 51 in completion order. Stored `attempts` has length 50 and contains attempt 1 followed by attempts 3 through 51 in order: attempt 2, the oldest non-first attempt, was dropped. Completing attempt 52 keeps attempt 1 and attempts 4 through 52. | `games/words/tests/storage.test.ts`: `W27 cap attempt history` |
| W28 | **r2.** Finish `W-0001`, start a replay, and submit one guess. Reload the page: the same replay resumes with that guess and preserves its `startedAt`. Switch the browser offline after the service worker has installed, submit another guess, and reload again offline. The replay still resumes with both guesses and does not reveal the answer or earlier grids. Finish the replay offline: it is appended to the word's history. | `e2e/words.spec.ts`: `W28 in-progress replay survives reload and offline` |
| W29 | **r2.** Serve two builds of the actual Words game from one origin with different versions. In the first version, complete a labeled first attempt and a labeled replay for one word, and start another replay with one submitted guess. Accept the update through the existing update banner. In the new version, `words:progress` remains schema version 1 and contains exactly the same attempts and timestamps, statistics are unchanged, and the unfinished replay resumes with its guess and `startedAt`. This also holds after going offline and reloading. | `e2e/words.spec.ts`: `W29 progress survives app update` |
