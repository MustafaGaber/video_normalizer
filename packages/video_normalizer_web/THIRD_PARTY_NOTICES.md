# Third-party notices

`assets/video_normalizer_worker.js`, the Web Worker this package ships,
is a bundle of this package's own worker code (`worker/src`, same licence as
the package) and one third-party library.

## mediabunny 1.66.5

- Purpose: reading (demuxing) MP4, MOV, WebM and Matroska files and writing
  (muxing) MP4 files, inside the worker.
- Author: Vanilagy and contributors
- Homepage and source code: <https://github.com/Vanilagy/mediabunny>
  (tag `v1.66.5`); the same sources are in the npm package
  [`mediabunny@1.66.5`](https://www.npmjs.com/package/mediabunny/v/1.66.5).
- Licence: Mozilla Public License 2.0. The full text is in
  [`third_party/mediabunny/LICENSE`](third_party/mediabunny/LICENSE).

The library is included unmodified, in minified ("Executable") form, as
permitted by section 3.2 of the licence. Its Source Code Form is available at
the addresses above. This package's own code is not derived from mediabunny's
files and stays under this package's licence; mediabunny's files stay under
the MPL 2.0.

To rebuild the bundle from source, or to verify it:

```
cd packages/video_normalizer_web/worker
npm ci          # installs exactly the versions in package-lock.json
npm run build   # writes ../assets/video_normalizer_worker.js
```

## Development-only tools

Used to build and test the worker; nothing of them is in the bundle or in an
app.

| Tool | Version | Licence |
|---|---|---|
| esbuild | 0.28.2 | MIT |
| TypeScript | 7.0.2 | Apache-2.0 |
| @types/dom-webcodecs (through mediabunny) | see `package-lock.json` | MIT |
