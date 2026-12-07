# Agent instructions

## Reviewing arbitrary diffs in Emacs

When asked to show a diff in Emacs, use the running server and the generic
`my/agent-review-diffs` interface from `review-diffs.el`:

```bash
emacsclient --eval '(my/agent-review-diffs "Review title"
  (quote ((:label "file.ext" :before "/absolute/before" :after "/absolute/after"))))'
```

Sources can be absolute file paths, live Emacs buffers, `(:text "contents")`,
or nil (empty). Enter/click opens read-only vdiff; Q returns to the list.
Supply appropriate before/after snapshots for the user's requested scope,
including files outside Git. Session diffs require actual pre-session versions;
do not equate Git HEAD with the starting state unless verified. Retain temporary
snapshot files while the review is open. Use `my/agent-review-changes` only
when the user wants all current Git-status changes.

Use `emacsclient` from PATH, or locate it in the installed Emacs distribution.
If the generic command is missing, locate this configuration's checkout and
load only its `review-diffs.el` into the running server; do not reload the
entire init or launch a second Emacs instance.
If the server is unavailable, ask the user to start Emacs.
