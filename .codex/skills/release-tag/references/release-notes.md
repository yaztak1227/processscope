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

Commit the notes before tagging. After the build succeeds, publish that file as the release body. Add a `Downloads` section only for files actually attached to that release; temporary CI artifacts are not release downloads. Verify every link and do not list an unverified platform, installer, notarization, or performance improvement.
