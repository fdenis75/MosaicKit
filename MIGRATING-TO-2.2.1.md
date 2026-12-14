# Migrating to MosaicKit 2.2.1

Applications using MosaicKit 2.2.0 can upgrade by updating their Swift package dependency.
This release only adds API. Saved configurations, output naming and deployment targets don't change.

## Naming tokens are now published

Apps that let people edit `outputDirectoryTemplate` or `filenameTemplate` can read the
supported tokens instead of hard-coding them:

```swift
MosaicConfiguration.directoryTemplateTokens   // [NamingToken]
MosaicConfiguration.filenameTemplateTokens
PreviewConfiguration.directoryTemplateTokens
PreviewConfiguration.filenameTemplateTokens

for token in MosaicConfiguration.filenameTemplateTokens {
  print(token.placeholder, token.summary)  // "{density}" "The density level, e.g. `M` or `XL`."
}
```

`NamingToken` is `Sendable`, `Hashable` and `Identifiable` (by `name`). Each list holds exactly the
tokens its template resolves, in display order. Any other `{token}` stays in the name as typed.

## Corrected token lists

Earlier doc comments and guides listed `{service}` and `{creator}`, which were removed long ago
and stay literal in a name. They also left out tokens that do work: `{exportMode}` in both
preview templates, `{scenes}` in both filename templates, and `{time}` in the preview filename.
Resolution itself is unchanged.

## Updating Tessera

After the 2.2.1 tag is available, update the MosaicKit version in Tessera's `project.yml`.
A token list hard-coded in Tessera can be replaced by these properties; one that offers
`{service}` or `{creator}` should drop them.
