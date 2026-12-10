# Changelog

All notable changes to Notebook are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and Notebook follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Before 1.0, a minor version (0.3.0) adds features, migrations or
settings, and a patch version (0.2.1) fixes bugs and security problems.

Each version says what to do when you upgrade to it, under **Upgrading**.
How to deploy a version is in the
[self-hosting guide](guides/self-hosting.md#upgrade).

## [Unreleased]

### Upgrading

Three migrations run with the deploy: a page's description, a database
record's page, and a database's templates. Nothing else to do for them.

The secrets a notebook has still open, with the same
`NOTEBOOK_VAULT_KEY` (or `SECRET_KEY_BASE`). A secret is written in the
new format when it is saved, or all at once with
`Notebook.Secrets.rotate()`. Version 0.2.0 does not read the new format:
to go back to it, give those secrets again.

### Added

- Single sign-on with OpenID Connect (Kanidm, Keycloak, Authentik,
  Google, Okta and others), set up in **Notebook settings → People** or
  with the `NOTEBOOK_OIDC_*` variables. An admin can limit it to some
  email domains, let people join without an invitation, and turn off
  password sign-in once their own account signs in with SSO; password
  sign-in stays on while no admin can sign in with SSO, and
  `NOTEBOOK_FORCE_PASSWORD_LOGIN=true` turns it back on. See the
  [self-hosting guide](guides/self-hosting.md#single-sign-on-openid-connect).
- A database's fields are edited in place (**Edit fields**): renamed,
  given another type, deleted, and the options of a select, a
  multi-select or a status given their names, colors and groups. A new
  select takes its options as it is added.
- A database's views keep a filter and sorts for everyone who opens them,
  shown as chips under the views, and their settings: a name, a board's
  field to group by and the fields on its cards, a calendar's date, a
  table's columns, a chart's kind and fields. A view can be deleted, but
  a database's last.
- A database record opens as a page of its own, of any kind (a text, a
  board, a table or a database): from a table's row menu (**Open**), a
  board's card or a calendar's day. The page shows the record's fields to
  change in place, keeps the record's title, has the database's people,
  and goes to the Archive with its record.
- Relations between databases: a relation field links a record to
  records of another database its editors can open (or of the same
  one), picked by a search in the table's cell or on the record's page.
  A two-way relation shows its links on the other database too, and
  needs its editors there.
- A person field may take several people (**Several people**), ticked
  in the table's cell or on the record's page; turned on or off, its
  values become a list or keep its first person.
- A database's table edits a multi-select, the people of a person field
  and a relation's links in their cells, as it edits a text.
- A gallery view: a card for each record, its cover the first image of a
  file field (or a link field's image), with the fields you choose. Its
  cards are small, medium or large, their covers cropped or whole, and
  wide, square or tall (as a book's, on narrower cards).
- **Import**: a CSV file's rows become a database's records. Each column
  goes to a field of the same name, to a new field of the type its
  values suggest, or is left out; a day is read month first or day
  first. A value a field does not take is left empty, and the import
  says which.
- Templates of a database's record pages (**Templates**): a page its
  editors write as its records' pages should start, a text or a board,
  with the values its new records start with. **Templates → a template**
  adds a record and opens its page, a copy of the template's; a record
  with no page may start from one too.
- A page's description, under its title, written in place by its editors
  (a board, a table and a database no longer show only their kind's
  hint).
- Agents' tools for all of it: `update_field`, `delete_field` and
  `add_field` with options (a relation, several people),
  `update_view` and `delete_view`, `import_records`,
  `add_record_from_template` and `describe_page`; `read_database` gives
  each view's id, options and query, and the database's templates.

### Changed

- The notebook's secrets are encrypted with
  [Strongbox](https://hex.pm/packages/strongbox): each has a key of its
  own, derived from the vault's key, and is bound to its column. The
  vault's keys, and how they rotate, are as before.
- The icon picker of a page shows faintly before its heading is hovered.
- A database's table has no filters of its own: a view's filters are the
  view bar's (Filter, Sort), saved for everyone and on every kind of view.
  A click on a column's header still sorts the table, for you alone.
- A database's table keeps the columns its editors move, resize, hide or
  pin, in its view, for everyone. Those of a reader stay theirs until
  they leave. A table open while someone saves a change to its view takes
  it without losing your place, except what you have changed yourself.
- A number shows in its unit: in a database's table, a currency number
  as money in its currency (`¥1,200,000`) and a percent number as the
  percentage it holds (`50` as `50%`); on a record's page, with its `%`
  or currency beside it. A chart of a percent number writes `50` as
  `50%`, where it wrote `5000%`.

### Security

- Updated dependencies with published advisories: Phoenix LiveView
  1.2.16 (cross-site scripting in `dynamic_tag/1`) and MDEx 0.15.1
  (CPU exhaustion on crafted Markdown, and a URL filter bypass).

## [0.2.0] - 2026-11-25

The first release. Before it, Notebook was deployed from `main`.

### Upgrading

Nothing to do: deploy the `v0.2.0` tag as you deployed `main`. A notebook
deployed from `main` before 2026-11-25 should upgrade, for the security
updates below.

### Included

- Four kinds of page: texts, boards, tables, and databases seen as a
  table, a board, a calendar or a chart. Each is a live room.
- Spaces (everyone's, each person's private one, and teams with members
  and roles), sharing of a page or a folder, icons and images.
- Comments and mentions, an Inbox, a bell and emails.
- Search and a command palette (⌘K).
- Publishing: a page on the web, or a folder as a blog with a feed, at an
  address of your own.
- Agents through the MCP server, with Pause and Stop, and the notebook's
  own bots, powered by Claude, within a monthly budget.
- Invite-only sign-ups, and files on the server's disk or in an
  S3-compatible bucket.
- A deploy with Kamal, on one server, with one SQLite file.

### Security

- Updated dependencies with published advisories: Phoenix 1.8.17,
  Phoenix LiveView 1.2.15, Plug 1.20.4, DBConnection 2.10.3 and idna
  8.0.0 ([#79](https://github.com/hattoriai/notebook/pull/79)).

### Added

- The MIT License ([#80](https://github.com/hattoriai/notebook/pull/80)).
- A security policy, for reporting a vulnerability privately
  ([#80](https://github.com/hattoriai/notebook/pull/80)).
- CI on each pull request: the format, the compiler with warnings as
  errors, Credo, the tests and Dialyzer
  ([#78](https://github.com/hattoriai/notebook/pull/78),
  [#81](https://github.com/hattoriai/notebook/pull/81),
  [#83](https://github.com/hattoriai/notebook/pull/83)), and a guide for
  contributing.

[Unreleased]: https://github.com/hattoriai/notebook/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/hattoriai/notebook/releases/tag/v0.2.0
