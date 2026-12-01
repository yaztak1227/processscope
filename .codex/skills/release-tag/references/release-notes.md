# Release notes for ProcessScope

Write for people using or installing the app. Lead with one short sentence describing the main user benefit. Keep change bullets concrete. Include only sections that apply and only behavior verified at the release commit.

For later releases, compare against the latest published release reachable from the branch; it may differ from the immediately preceding Git tag. Use the actual configured public repository URL for a changelog link. For the first release, omit a comparison link because there is no previous release.

## Template

```markdown
One sentence describing the main user benefit.

## Fixes

- Describe a user-visible problem that was fixed.

## Improvements

- Describe another verified user-visible change.

## Upgrade notes

- State required actions or compatibility changes, when applicable.
```

Remove empty sections. For an initial release, a `Features` section can replace `Fixes` and `Improvements`. State the supported macOS version and whether the release supplies source code or a verified installer.

Commit the notes before tagging. The tag-triggered Release workflow uses that file as the release body and appends a `Downloads` section after both native builds pass. It attaches Apple Silicon and Intel ZIPs and SHA-256 files before publishing the draft. Temporary artifacts from manual workflow runs are not release downloads. Verify every asset, checksum, and link, and keep GitLab notes linked to the verified GitHub downloads. Do not list an unverified platform, installer, notarization, or performance improvement.
