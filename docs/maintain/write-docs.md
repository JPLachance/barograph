# Write documentation

Documentation is part of the change. If a change makes a page wrong, correct the page in the
same pull request.

## Where to write

Each page has one type of reader and one job.

| Folder | The reader wants to… | A page contains |
|---|---|---|
| `docs/use/` | Do something | Steps for one task |
| `docs/reference/` | Look something up | Facts in tables, complete |
| `docs/explain/` | Understand something | Reasons and limits |
| `docs/maintain/` | Change barograph | Tasks and rules for maintainers |
| `docs/adr/` | Know why | One decision per page. See [Decision records](../adr/README.md). |
| `docs/security/` | Know what we protect | Threats and their measures |

The `README.md` in the main folder helps a new user decide and install. Put the details in
`docs/`, and link to them.

| You changed | Update |
|---|---|
| A command or an option | [Commands](../reference/commands.md) |
| A setting | [Configuration](../reference/configuration.md) |
| A metric | [Metrics](../reference/metrics.md) |
| A file, a service or a port | [Files and ports](../reference/files-and-ports.md) |
| Something that a user sees | [CHANGELOG.md](../../CHANGELOG.md) |

## Rules

1. **Write each fact in one place.** Link to it from the other pages.
2. **Describe barograph as it is now.** Plans go in issues. Reasons go in decision records.
3. **Test each command** before you write it, on a Mac.
4. **Never show data from a real Mac.** Use made-up data in examples and pictures.
5. **Add each new page to the [index](../README.md).**

## Style

We use the ideas of [Simplified Technical English](https://www.asd-ste100.org), so that people
who learned English later can read every page.

- Write short sentences: 20 words or fewer in steps, 25 in other text.
- Give one instruction in each sentence. Start with the verb.
- Say who does what: "barograph deletes the data", not "the data is deleted".
- Use one word for one thing. Use the words of the [glossary](../reference/glossary.md).
- Explain a technical word when it first appears, or link to the glossary.
- Put the condition first: "If you use the root exporter, run…".
- Remove each word that does not help the reader.

## Help people find barograph

Most people arrive from a search engine, GitHub's search or an AI assistant. They search for
their problem, not for our name.

- Write the title as the reader's problem or task, with the words that they use: "why your Mac
  was slow".
- Say what the page gives in the first two sentences. Search engines and AI assistants often
  show only these.
- Write "Mac" or "macOS" in the title or the first sentence of a page for users.
- Describe each picture in its alternative text.
- Make only claims that the reader can check. In the [comparison](../explain/compare.md), say
  where another tool is better, and check each fact again when you change the page.
- Do not repeat words only for a search engine.

GitHub's search also uses the description and the topics of the repository. An administrator
changes them on the repository's page, and the link preview (`docs/images/social-preview.png`)
in *Settings*.

## Check your pages

```bash
python3 -I scripts/tests/docs-check.py
```

This finds broken links, pages that are not in the index, and commands, settings and metrics
that the reference pages do not list. CI runs it too.

## Update the pictures

`docs/images/demo_data.py` writes six hours of made-up metrics.

1. Start a VictoriaMetrics and a Grafana with no real data. `scripts/tests/e2e-stack.sh` shows
   the options.
2. Send the made-up data to VictoriaMetrics:

   ```bash
   python3 -I docs/images/demo_data.py |
     curl --netrc-file vm.netrc --data-binary @- http://127.0.0.1:28428/api/v1/import/prometheus
   ```

3. Take the pictures of *macOS Overview* and *macOS Process Explorer*, over the last six hours.
4. Save them in `docs/images/`, with the same names.
