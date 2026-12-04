# CLAUDE.md

Guidelines for AI agents working in this repository.

## Project

Terraform module that manages an `active` and a `backup` random password,
with backup-only rotation and active/backup swap. See `TASK.md` for the
requirements, acceptance criteria and implementation checklist.

## Language

- Write everything that ends up in the repository in **English only**:
  code comments, commit messages, PR titles and descriptions, README,
  `TASK.md`, design notes and decision records.
- This applies even when the conversation with the user is in another language.

## Commits

- **Never** include links to Claude sessions or chats in commit messages,
  PR descriptions or any file (no `Claude-Session:` trailer, no
  `claude.ai/...` URLs).
- The `Co-Authored-By: Claude ...` trailer is allowed.
- Use Conventional Commits (`feat:`, `fix:`, `test:`, `docs:`, `chore:`, `ci:`).
- One logical change per commit; tick the matching item in the `TASK.md`
  checklist in the same commit that completes it.

## Decisions

- Record design decisions (chosen option, rejected alternatives, reasoning)
  in English in `docs/decisions.md` or the README "Design decisions" section.
