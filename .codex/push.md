# Push checklist

## Every push

- Review the exact staged diff and publish only intended changes.
- Keep `README.md` and `README.ja.md` aligned in feature claims, examples, images, supported platforms, and installation steps. Verify local links and image files.
- Check that documentation screenshots accurately represent the current UI and clearly identify demo data.
- Run tests appropriate to code changes. Documentation-only changes require link, content, image, and privacy checks; repeat runtime tests or builds when runtime files changed or earlier evidence no longer matches.
- Push the intended branch to the configured GitHub and GitLab remotes. Verify both remote commits and leave a clean working tree. Do not use force pushes.

## Version updates and release tags

- Follow [the release-tag skill](skills/release-tag/SKILL.md), including committed release notes and publication after successful validation.
- Fetch tags from both remotes before choosing a version. Inspect tags and published release history reachable from the intended branch. Resolve mismatches without overwriting a published tag.
- Name release tags `v{major}.{minor}.{patch}`. Match `CFBundleShortVersionString` and advance `CFBundleVersion` for a new app version. An initial tag can use the current validated version when no earlier tag exists.
- Inspect every localization resource when translations are introduced. Check equivalent keys, translated values, and matching placeholders across all languages; do not fill missing translations with English fallback text. The current Japanese UI has no separate locale resource set, so verify both README languages instead.
- Commit release notes before tagging. Push the branch, create an annotated tag on that exact commit, then push and verify the same tag object and peeled commit on both remotes.
- Publish only verified release notes and existing download assets. Do not claim an ad-hoc-signed local build is notarized or promise an unmeasured performance improvement.
- The Release workflow builds and tests Apple Silicon and Intel apps on tag pushes. Wait for both builds and automatic GitHub Release publication before verifying downloads. Retry a failed tag workflow to resume its draft for the same commit; never replace a published release. A manual workflow run produces temporary Actions artifacts only; it never publishes a release. Keep GitLab release notes aligned and link to the verified GitHub downloads.
