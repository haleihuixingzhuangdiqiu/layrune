# Swift client contract fixtures

`swift-client-contract.json` is synthetic output from the actual `FigmaOAuthAttempt` implementation, using the RFC 7636 verifier bytes as deterministic input. It is not copied from a user's login. The helper never reads Keychain or contacts any server: requests made by `FigmaOAuthBrokerClient` are captured by an in-memory `URLProtocol`, with the production HTTPS configuration and URL validation preserved.

`client-contract.test.mjs` optionally invokes the compiled helper through `FIGMAN_SWIFT_CONTRACT_HELPER`. With that variable present, tests send HTTP only to a random `127.0.0.1` port, then use the real Swift Core to validate the resulting callback, produce the exchange and refresh request bodies, and decode the broker response. Mock Figma responses and all token/code/secret strings are synthetic. Without the helper, cross-language tests are explicitly skipped; the checked-in fixture consistency test still runs.

On the development Mac, from the task directory containing `outputs/` and `work/`, after a current Debug Core build:

```sh
swiftc -parse-as-library \
  -I work/figman-swift-build/arm64-apple-macosx/debug/Modules \
  -module-cache-path work/swift-module-cache \
  outputs/FigmaWorkbench/broker/tests/fixtures/swift-client-contract.swift \
  work/figman-swift-build/arm64-apple-macosx/debug/FigmaWorkbenchCore.build/*.swift.o \
  -o work/swift-client-contract

FIGMAN_SWIFT_CONTRACT_HELPER="$PWD/work/swift-client-contract" \
  node --test outputs/FigmaWorkbench/broker/tests/client-contract.test.mjs
```

No compiled helper or application bundle belongs in a broker deployment. The helper requires a Debug Core module with testability enabled; it does not change application sources or relax production TLS requirements.
