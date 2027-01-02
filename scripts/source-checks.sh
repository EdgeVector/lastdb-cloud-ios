#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

grep_files_report() {
  local pattern="$1"
  shift

  if [[ "$#" -eq 0 ]]; then
    return 1
  fi

  grep -En -- "$pattern" "$@"
}

grep_repo_report() {
  local pattern="$1"
  local files=()
  local file

  while IFS= read -r -d '' file; do
    if [[ "$file" != "scripts/source-checks.sh" && -f "$file" && ! -L "$file" ]]; then
      files+=("$file")
    fi
  done < <(git ls-files --cached --others --exclude-standard -z)

  grep_files_report "$pattern" "${files[@]}"
}

repository_files=()
source_files=()
app_source_files=()
non_network_app_source_files=()
swift_source_files=()
while IFS= read -r -d '' file; do
  [[ -f "$file" && ! -L "$file" ]] || continue
  repository_files+=("$file")
  case "$file" in
    *.swift|*.m|*.mm|*.h|*.plist|*.xcprivacy|*.pbxproj|*.xcscheme|*.xcconfig|\
    *.entitlements|*.json|*.yaml|*.yml|*.toml|*.sh|*.env|*.config|*.storekit|\
    *.xcstrings|*.xml|*.txt|*.strings|*.stringsdict)
      if [[ "$file" != "scripts/source-checks.sh" ]]; then
        source_files+=("$file")
      fi
      ;;
  esac
  if [[ "$file" == *.swift ]]; then
    swift_source_files+=("$file")
  fi
  if [[ "$file" == LastDBCloud/* ]]; then
    app_source_files+=("$file")
    if [[ "$file" != "LastDBCloud/CloudAccountClient.swift" ]]; then
      non_network_app_source_files+=("$file")
    fi
  fi
done < <(git ls-files --cached --others --exclude-standard -z)

plutil -lint LastDBCloud/PrivacyInfo.xcprivacy >/dev/null
xmllint --noout LastDBCloud.xcodeproj/xcshareddata/xcschemes/LastDBCloud.xcscheme
swiftc -parse LastDBCloud/*.swift
for file in "${swift_source_files[@]}"; do
  if ! swiftc -frontend -dump-parse "$file" >/dev/null 2>&1; then
    echo "$file:1: Swift syntax tree could not be proved." >&2
    exit 1
  fi
done

if grep_files_report \
  '(AKIA[0-9A-Z]{16}|BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY|LASTDB_DEV_ENVIRONMENTS_JSON)' \
  "${source_files[@]}"; then
  echo "Public-boundary check found a forbidden credential or private environment value." >&2
  exit 1
fi

simulator_proof="scripts/simulator-proof.sh"
simulator_proof_source="$(<"$simulator_proof")"

require_simulator_proof_fragment() {
  local fragment="$1"
  local message="$2"

  if [[ "$simulator_proof_source" != *"$fragment"* ]]; then
    printf '%s: %s\n' "$simulator_proof" "$message" >&2
    exit 1
  fi
}

require_simulator_proof_fragment \
  $'xcodebuild_log="${RUNNER_TEMP}/lastdb-cloud-ios-xcodebuild.log"' \
  "raw xcodebuild output must remain in the runner temporary directory"
require_simulator_proof_fragment \
  $'  build >"$xcodebuild_log" 2>&1\nxcodebuild_status=$?\nset -e' \
  "xcodebuild stdout and stderr must be combined before its original status is captured"
require_simulator_proof_fragment \
  $'      marker = ": error: "\n      marker_position = index($0, marker)' \
  "the deterministic Swift error selector is missing"
require_simulator_proof_fragment \
  $'      if (location !~ /\\.swift:[[:digit:]]+:[[:digit:]]+$/) {' \
  "the Swift filename, line and column boundary is missing"
require_simulator_proof_fragment \
  $'      sub(/^.*\\//, "", location)\n      message = substr($0, marker_position + length(marker))\n      print location marker message\n      exit\n    }\n  \' "$xcodebuild_log" 2>/dev/null)"; then\n    selector_succeeded=true\n  else\n    selector_succeeded=false\n  fi' \
  "the selector must strip the source directory, stop after one line, suppress its stderr and record failure"
require_simulator_proof_fragment \
  $'  if [[ "$selector_succeeded" != true ]]; then\n    printf \'xcodebuild failed with status %s; Swift compiler diagnostic selection failed.\\n\' \\\n      "$xcodebuild_status" >&2\n  elif [[ -n "$swift_diagnostic" ]]; then' \
  "selector failure must use fixed wording distinct from a selected Swift diagnostic"
require_simulator_proof_fragment \
  $'  else\n    printf \'xcodebuild failed with status %s; no Swift compiler diagnostic was found.\\n\' \\\n      "$xcodebuild_status" >&2\n  fi' \
  "a successful selector with no match must use its fixed no-diagnostic wording"
require_simulator_proof_fragment \
  $'  printf \'Raw xcodebuild output remains in the runner temporary directory.\\n\' >&2\n  exit "$xcodebuild_status"' \
  "the failure path must report retention without a resolved path and return xcodebuild's status"

if [[ "$(grep -Fc '$xcodebuild_log' "$simulator_proof")" -ne 2 ]] \
  || grep -Eq '\.swift:.*: note:|Swift compiler note' "$simulator_proof"; then
  printf '%s: the raw log must have only its fixed definition and stderr-suppressed selector reference, with no Swift notes\n' \
    "$simulator_proof" >&2
  exit 1
fi

require_simulator_proof_fragment \
  $'if [[ $cleanup_status -ne 0 ]]; then\n    if [[ $proof_status -ne 0 ]]; then\n      printf \'Proof failed with status %s before simulator cleanup also failed.\\n\' "$proof_status" >&2\n      exit "$proof_status"\n    fi\n    exit "$cleanup_status"\n  fi\n\n  exit "$proof_status"\n}\ntrap \'cleanup "$?"\' EXIT' \
  "proof failure and cleanup precedence changed"
for accessibility_fragment in \
  '.accessibilityIdentifier("cloud.account.not-connected")' \
  '.accessibilityIdentifier("cloud.storekit.unconfigured")'; do
  if ! grep -Fq -- "$accessibility_fragment" LastDBCloud/CloudAccountView.swift; then
    echo "The production Cloud view lost an accessibility identifier." >&2
    exit 1
  fi
done
for unified_plans_fragment in \
  'enum CloudStorageFormatter' \
  'struct CloudPlanRecord' \
  'var displayPlans: [CloudPlanRecord]' \
  'var additionalPlanPurchaseNotice: String?' \
  'This adds another 100 GB for $10 a month.'; do
  if ! grep -Fq -- "$unified_plans_fragment" LastDBCloud/CloudCommerceState.swift; then
    echo "The Cloud commerce model lost a required unified-plans or additive-storage contract." >&2
    exit 1
  fi
done
for unified_plans_view_fragment in \
  'Total storage' \
  'Over storage limit' \
  'Nothing is deleted while any plan is active.' \
  'Syncing stops when no plan is active. Data on your own devices stays.' \
  'confirmation.additionalPlanNotice'; do
  if ! grep -Fq -- "$unified_plans_view_fragment" LastDBCloud/CloudAccountView.swift; then
    echo "The Cloud account view lost a required unified-plans or additive-notice presentation." >&2
    exit 1
  fi
done
if ! grep -Fq -- '.accessibilityIdentifier("apps.catalog.not-configured")' LastDBCloud/CompatibleAppsView.swift; then
  echo "The production Apps view lost its catalog accessibility identifier." >&2
  exit 1
fi

for sync_boundary_fragment in \
  '.accessibilityIdentifier("cloud.direct-sync.unconfigured")' \
  'No approved status adapter is connected in this production app.' \
  'No database or service was contacted to produce this state.'; do
  if ! grep -Fq -- "$sync_boundary_fragment" LastDBCloud/DatabaseSyncView.swift; then
    echo "The production Sync view lost its honest unconfigured state." >&2
    exit 1
  fi
done

for direct_sync_truth_fragment in \
  'let backend: BackendSelection' \
  'let ownerPublication: OwnerPublication' \
  'let authority: Authority' \
  'let supportedRead: SupportedRead' \
  'case completedTurn'; do
  if ! grep -Fq -- "$direct_sync_truth_fragment" LastDBCloud/DatabaseSyncState.swift; then
    echo "The dormant database model lost a required independent Direct Sync truth." >&2
    exit 1
  fi
done
for direct_sync_truth_fragment in \
  'That alone does not establish Direct availability.' \
  'Direct selected' \
  'Backend selection waiting' \
  'Owner publication accepted' \
  'Actual owner authority was reported for this database.' \
  'A supported \(roleName(role).lowercased()) read was reported for the accepted publication.'; do
  if ! grep -Fq -- "$direct_sync_truth_fragment" LastDBCloud/DatabaseSyncView.swift; then
    echo "The dormant database view lost a required independent Direct Sync truth." >&2
    exit 1
  fi
done
if grep -Eq -- 'case relay' LastDBCloud/DatabaseSyncState.swift \
  || grep -Eq -- 'case \.relay|Relay selected' LastDBCloud/DatabaseSyncView.swift; then
  echo "Database sync must remain Direct Sync-only without legacy relay selection." >&2
  exit 1
fi
if grep -Eq -- 'case ready|title: "Ready"' \
  LastDBCloud/DatabaseSyncState.swift LastDBCloud/DatabaseSyncView.swift; then
  echo "A completed database turn must not be presented as Direct-ready." >&2
  exit 1
fi

app_icon_png="LastDBCloud/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
app_icon_sips="$(sips -g pixelWidth -g pixelHeight -g hasAlpha -g space "$app_icon_png")"
if ! grep -Fq -- 'pixelWidth: 1024' <<<"$app_icon_sips" \
  || ! grep -Fq -- 'pixelHeight: 1024' <<<"$app_icon_sips" \
  || ! grep -Fq -- 'hasAlpha: no' <<<"$app_icon_sips" \
  || ! grep -Fq -- 'space: RGB' <<<"$app_icon_sips"; then
  echo "The app icon must be an opaque 1024x1024 RGB PNG." >&2
  exit 1
fi

testflight_script="scripts/testflight.sh"
if [[ ! -x "$testflight_script" ]]; then
  echo "scripts/testflight.sh must be executable." >&2
  exit 1
fi
for testflight_fragment in \
  'chmod 700 "$WORK"' \
  'chmod 600 "$KEY_PATH"' \
  'umask 077' \
  'xcodebuild "$@" >"$log_file" 2>&1' \
  'CODE_SIGNING_ALLOWED=NO' \
  'Assets.car' \
  'PrivacyInfo.xcprivacy'; do
  if ! grep -Fq -- "$testflight_fragment" "$testflight_script"; then
    printf '%s: missing required archive or key-isolation check (%s)\n' \
      "$testflight_script" "$testflight_fragment" >&2
    exit 1
  fi
done
if [[ "$(grep -Ec '^[[:space:]]*xcodebuild([[:space:]]|$)' "$testflight_script")" != "1" ]]; then
  printf '%s: all xcodebuild invocations must go through the log-isolated wrapper\n' \
    "$testflight_script" >&2
  exit 1
fi

swift - "${swift_source_files[@]}" <<'SWIFT'
import Foundation

enum Kind {
    case word(String)
    case string(empty: Bool)
    case symbol(Character)
    case newline
}

struct Token {
    let kind: Kind
    let line: Int
    let column: Int

    var spelling: String {
        switch kind {
        case let .word(value): value
        case let .string(empty): empty ? "\"\"" : "\"+\""
        case let .symbol(value): String(value)
        case .newline: "\\n"
        }
    }
}

struct Failure {
    let path: String
    let token: Token
    let message: String
}

func lex(_ source: String, path: String) throws -> [Token] {
    let characters = Array(source)
    var index = 0
    var line = 1
    var column = 1

    func matches(_ text: [Character], at start: Int) -> Bool {
        guard start + text.count <= characters.count else { return false }
        return Array(characters[start..<(start + text.count)]) == text
    }
    func advance() {
        if characters[index] == "\n" {
            line += 1
            column = 1
        } else {
            column += 1
        }
        index += 1
    }

    func scan(interpolation: Bool) throws -> [Token] {
        var tokens: [Token] = []
        var parenthesisDepth = 0

        while index < characters.count {
            let character = characters[index]
            if interpolation, character == ")", parenthesisDepth == 0 {
                advance()
                return tokens
            }
        if character == "\n" {
            tokens.append(Token(kind: .newline, line: line, column: column))
            advance()
            continue
        }
        if character.isWhitespace {
            advance()
            continue
        }
        if matches(["/", "/"], at: index) {
            advance(); advance()
            while index < characters.count, characters[index] != "\n" { advance() }
            continue
        }
        if matches(["/", "*"], at: index) {
            advance(); advance()
            var depth = 1
            while index < characters.count, depth > 0 {
                if matches(["/", "*"], at: index) {
                    advance(); advance(); depth += 1
                } else if matches(["*", "/"], at: index) {
                    advance(); advance(); depth -= 1
                } else {
                    advance()
                }
            }
            guard depth == 0 else {
                throw NSError(domain: path, code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "unterminated block comment"
                ])
            }
            continue
        }

        var hashCount = 0
        while index + hashCount < characters.count,
              characters[index + hashCount] == "#" {
            hashCount += 1
        }
        let quote = index + hashCount
        if quote < characters.count, characters[quote] == "\"" {
            let tokenLine = line
            let tokenColumn = column
            for _ in 0..<hashCount { advance() }
            let multiline = matches(["\"", "\"", "\""], at: index)
            let quoteWidth = multiline ? 3 : 1
            for _ in 0..<quoteWidth { advance() }
            var empty = true
            var closed = false
            while index < characters.count {
                let closes = multiline
                    ? matches(["\"", "\"", "\""], at: index)
                    : characters[index] == "\""
                if closes {
                    let hashesStart = index + quoteWidth
                    let hashesClose = (0..<hashCount).allSatisfy {
                        hashesStart + $0 < characters.count
                            && characters[hashesStart + $0] == "#"
                    }
                    if hashesClose {
                        for _ in 0..<(quoteWidth + hashCount) { advance() }
                        closed = true
                        break
                    }
                }
                empty = false
                let interpolationStart = characters[index] == "\\"
                    && (0..<hashCount).allSatisfy {
                        index + 1 + $0 < characters.count
                            && characters[index + 1 + $0] == "#"
                    }
                    && index + 1 + hashCount < characters.count
                    && characters[index + 1 + hashCount] == "("
                if interpolationStart {
                    advance()
                    for _ in 0..<hashCount { advance() }
                    advance()
                    tokens.append(contentsOf: try scan(interpolation: true))
                } else if hashCount == 0, characters[index] == "\\",
                          index + 1 < characters.count {
                    advance(); advance()
                } else {
                    advance()
                }
            }
            guard closed else {
                throw NSError(domain: path, code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "unterminated string literal"
                ])
            }
            tokens.append(Token(
                kind: .string(empty: empty),
                line: tokenLine,
                column: tokenColumn
            ))
            continue
        }

        if character == "_" || character.isLetter {
            let start = index
            let tokenLine = line
            let tokenColumn = column
            advance()
            while index < characters.count,
                  characters[index] == "_" || characters[index].isLetter
                    || characters[index].isNumber {
                advance()
            }
            tokens.append(Token(
                kind: .word(String(characters[start..<index])),
                line: tokenLine,
                column: tokenColumn
            ))
            continue
        }

        if interpolation, character == "(" { parenthesisDepth += 1 }
        if interpolation, character == ")" { parenthesisDepth -= 1 }
        tokens.append(Token(kind: .symbol(character), line: line, column: column))
        advance()
        }
        if interpolation {
            throw NSError(domain: path, code: 4, userInfo: [
                NSLocalizedDescriptionKey: "unterminated string interpolation"
            ])
        }
        return tokens
    }
    return try scan(interpolation: false).sorted {
        ($0.line, $0.column) < ($1.line, $1.column)
    }
}

func word(_ token: Token) -> String? {
    if case let .word(value) = token.kind { return value }
    return nil
}

func compact(_ tokens: ArraySlice<Token>) -> String {
    tokens.map(\.spelling).joined()
}

func matchingParen(in tokens: [Token], open: Int) -> Int? {
    guard tokens.indices.contains(open), tokens[open].spelling == "(" else { return nil }
    var depth = 0
    for index in open..<tokens.count {
        if tokens[index].spelling == "(" { depth += 1 }
        if tokens[index].spelling == ")" {
            depth -= 1
            if depth == 0 { return index }
        }
    }
    return nil
}

struct SourceRange {
    let startLine: Int
    let startColumn: Int
    let endLine: Int
    let endColumn: Int

    func contains(_ token: Token) -> Bool {
        let afterStart = token.line > startLine
            || (token.line == startLine && token.column >= startColumn)
        let beforeEnd = token.line < endLine
            || (token.line == endLine && token.column <= endColumn)
        return afterStart && beforeEnd
    }
}

struct ParsedDeclaration {
    let kind: String
    let name: String
    let range: SourceRange
    let parent: Int?
}

func firstCapture(_ pattern: String, in text: String) -> [String]? {
    let expression = try! NSRegularExpression(pattern: pattern)
    let full = NSRange(text.startIndex..<text.endIndex, in: text)
    guard let match = expression.firstMatch(in: text, range: full) else { return nil }
    return (1..<match.numberOfRanges).map { index in
        let range = match.range(at: index)
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else {
            return ""
        }
        return String(text[swiftRange])
    }
}

func parsedDeclarations(path: String) throws -> [ParsedDeclaration] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["swiftc", "-frontend", "-dump-parse", path]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0,
          let dump = String(data: data, encoding: .utf8) else {
        throw NSError(domain: path, code: 3, userInfo: [
            NSLocalizedDescriptionKey: "Swift syntax tree could not be read"
        ])
    }

    var declarations: [ParsedDeclaration] = []
    var stack: [(indent: Int, declaration: Int)] = []
    for line in dump.split(separator: "\n", omittingEmptySubsequences: false) {
        let text = String(line)
        let indent = text.prefix { $0 == " " }.count
        guard let header = firstCapture(
            #"\((struct_decl|class_decl|enum_decl|protocol_decl|extension_decl|func_decl|constructor_decl|typealias(?:_decl)?|var_decl)\b"#,
            in: text
        ), let bounds = firstCapture(
            #"range=\[[^\]]*:(\d+):(\d+) - line:(\d+):(\d+)\]"#,
            in: text
        ) else { continue }
        while let last = stack.last, last.indent >= indent { stack.removeLast() }
        let quoted = firstCapture(#"\] \"([^\"]+)\""#, in: text)?.first ?? ""
        let declaration = ParsedDeclaration(
            kind: header[0],
            name: quoted,
            range: SourceRange(
                startLine: Int(bounds[0])!,
                startColumn: Int(bounds[1])!,
                endLine: Int(bounds[2])!,
                endColumn: Int(bounds[3])!
            ),
            parent: stack.last?.declaration
        )
        declarations.append(declaration)
        stack.append((indent, declarations.count - 1))
    }
    return declarations
}

func tokens(in range: SourceRange, from tokens: [Token]) -> ArraySlice<Token> {
    let indices = tokens.indices.filter { range.contains(tokens[$0]) }
    guard let first = indices.first, let last = indices.last else { return tokens[0..<0] }
    return tokens[first...last]
}

func owningType(
    of declaration: Int,
    declarations: [ParsedDeclaration]
) -> ParsedDeclaration? {
    var current = declarations[declaration].parent
    while let index = current {
        let candidate = declarations[index]
        if ["struct_decl", "class_decl", "enum_decl", "protocol_decl"].contains(candidate.kind) {
            return candidate
        }
        current = candidate.parent
    }
    return nil
}

let adapterPath = "LastDBCloud/StoreKitCommerceClient.swift"
let accountPath = "LastDBCloud/CloudAccountClient.swift"
let accountViewPath = "LastDBCloud/CloudAccountView.swift"
let rootPath = "LastDBCloud/LastDBCloudApp.swift"
let frameworkSymbols: Set<String> = ["StoreKit", "Product", "Transaction", "AppStore"]
let guardedTypes: Set<String> = [
    "StoreKit", "Product", "Transaction", "AppStore",
    "StoreKitProductConfiguration", "StoreKitCommerceClient",
    "StoreKitReconciliation", "UnconfiguredStoreKitReconciliation"
]
let escapedGuardedIdentifiers = guardedTypes.union([
    "configured", "unconfigured"
])
var failures: [Failure] = []
var storeKitImports = 0
var adapterImports: [String] = []
var mainDeclarations: [(path: String, token: Token, name: String?)] = []
var productLoads: [(path: String, token: Token)] = []
var sources: [String: (tokens: [Token], declarations: [ParsedDeclaration])] = [:]

for path in CommandLine.arguments.dropFirst() {
    let source = try String(contentsOfFile: path, encoding: .utf8)
    let allTokens = try lex(source, path: path)
    let compactTokens = allTokens.filter {
        if case .newline = $0.kind { return false }
        return true
    }
    let declarations = try parsedDeclarations(path: path)
    sources[path] = (compactTokens, declarations)

    for index in compactTokens.indices where index + 2 < compactTokens.count {
        guard compactTokens[index].spelling == "@",
              word(compactTokens[index + 1]) == "main" else { continue }
        let name = index + 3 < compactTokens.count
            && ["struct", "class"].contains(word(compactTokens[index + 2]) ?? "")
            ? word(compactTokens[index + 3])
            : nil
        mainDeclarations.append((path, compactTokens[index], name))
    }

    for index in compactTokens.indices where index > 0 && index + 1 < compactTokens.count {
        guard let name = word(compactTokens[index]),
              escapedGuardedIdentifiers.contains(name),
              compactTokens[index - 1].spelling == "`",
              compactTokens[index + 1].spelling == "`" else { continue }
        failures.append(Failure(
            path: path,
            token: compactTokens[index],
            message: "escaped guarded StoreKit boundary identifiers are forbidden"
        ))
    }

    let lexicalTypealiases = compactTokens.filter { word($0) == "typealias" }
    let parsedTypealiases = declarations.filter {
        $0.kind == "typealias" || $0.kind == "typealias_decl"
    }
    if lexicalTypealiases.count != parsedTypealiases.count {
        failures.append(Failure(
            path: path,
            token: lexicalTypealiases.first
                ?? Token(kind: .word("typealias"), line: 1, column: 1),
            message: "parsed declaration identity could not account for every typealias"
        ))
    }

    let frameworkDeclarationKeywords: Set<String> = [
        "struct", "class", "enum", "actor", "protocol", "extension", "typealias"
    ]
    for index in compactTokens.indices where index + 1 < compactTokens.count {
        guard frameworkDeclarationKeywords.contains(word(compactTokens[index]) ?? ""),
              frameworkSymbols.contains(word(compactTokens[index + 1]) ?? "") else { continue }
        failures.append(Failure(
            path: path,
            token: compactTokens[index + 1],
            message: "StoreKit framework symbols may not be shadowed by declarations"
        ))
    }

    var lineStart = 0
    while lineStart < allTokens.count {
        var lineEnd = lineStart
        while lineEnd < allTokens.count {
            if case .newline = allTokens[lineEnd].kind { break }
            lineEnd += 1
        }
        let lineTokens = Array(allTokens[lineStart..<lineEnd])
        if lineTokens.contains(where: { word($0) == "import" }) {
            if path == adapterPath,
               lineTokens.count == 2,
               word(lineTokens[0]) == "import",
               let module = word(lineTokens[1]) {
                adapterImports.append(module)
            } else if path == adapterPath {
                failures.append(Failure(
                    path: path,
                    token: lineTokens.first!,
                    message: "the StoreKit adapter permits only exact unaliased imports"
                ))
            }
        }
        if lineTokens.contains(where: { word($0) == "import" })
            && lineTokens.contains(where: { word($0) == "StoreKit" }) {
            storeKitImports += 1
            if path != adapterPath || lineTokens.map(\.spelling) != ["import", "StoreKit"] {
                failures.append(Failure(
                    path: path,
                    token: lineTokens.first(where: { word($0) == "StoreKit" })!,
                    message: "only the adapter may use the exact unaliased StoreKit import"
                ))
            }
        }
        lineStart = lineEnd + 1
    }

    for (declarationIndex, declaration) in declarations.enumerated()
    where declaration.kind == "typealias" || declaration.kind == "typealias_decl" {
        let declarationTokens = tokens(in: declaration.range, from: compactTokens)
        if declarationTokens.contains(where: { guardedTypes.contains(word($0) ?? "") }) {
            failures.append(Failure(
                path: path,
                token: declarationTokens.first ?? Token(kind: .word("typealias"), line: 1, column: 1),
                message: "aliases of guarded StoreKit boundary types are not permitted"
            ))
        }
        _ = declarationIndex
    }
    for declaration in declarations where frameworkSymbols.contains(declaration.name) {
        failures.append(Failure(
            path: path,
            token: tokens(in: declaration.range, from: compactTokens).first
                ?? compactTokens.first!,
            message: "StoreKit framework symbols may not be shadowed by declarations"
        ))
    }
}

guard let adapter = sources[adapterPath] else {
    fatalError("missing StoreKit adapter source")
}
let adapterTokens = adapter.tokens
let adapterDeclarations = adapter.declarations
let clientTypes = adapterDeclarations.indices.filter {
    adapterDeclarations[$0].kind == "class_decl"
        && adapterDeclarations[$0].name == "StoreKitCommerceClient"
}
let configurationTypes = adapterDeclarations.indices.filter {
    adapterDeclarations[$0].kind == "struct_decl"
        && adapterDeclarations[$0].name == "StoreKitProductConfiguration"
}
if clientTypes.count != 1 || configurationTypes.count != 1 {
    failures.append(Failure(
        path: adapterPath,
        token: adapterTokens.first!,
        message: "guarded StoreKit boundary declarations must be unique"
    ))
}

let clientType = clientTypes.first
func clientFunction(named name: String) -> [Int] {
    adapterDeclarations.indices.filter { index in
        adapterDeclarations[index].kind == "func_decl"
            && adapterDeclarations[index].name == name
            && owningType(of: index, declarations: adapterDeclarations)?.name
                == "StoreKitCommerceClient"
    }
}

let unconfiguredFunctions = clientFunction(named: "unconfigured()")
let configuredFunctions = clientFunction(named: "configured(configuration:reconciliation:)")
let loadFunctions = clientFunction(named: "loadOffering()")
if unconfiguredFunctions.count != 1 || configuredFunctions.count != 1
    || loadFunctions.count != 1 || clientType == nil {
    failures.append(Failure(
        path: adapterPath,
        token: adapterTokens.first!,
        message: "StoreKit factories and product loader must have unique declaration identities"
    ))
}
let configurationDeclarations = adapterDeclarations.indices.filter {
    adapterDeclarations[$0].kind == "var_decl"
        && adapterDeclarations[$0].name == "configuration"
}
if configurationDeclarations.count != 1
    || owningType(of: configurationDeclarations[0], declarations: adapterDeclarations)?.name
        != "StoreKitCommerceClient" {
    failures.append(Failure(
        path: adapterPath,
        token: adapterTokens.first!,
        message: "the client must have exactly one parsed configuration property"
    ))
}
let unconfiguredRange = unconfiguredFunctions.first.map { adapterDeclarations[$0].range }
let configuredRange = configuredFunctions.first.map { adapterDeclarations[$0].range }
let loadRange = loadFunctions.first.map { adapterDeclarations[$0].range }
let unconfiguredBody = unconfiguredRange.map { compact(tokens(in: $0, from: adapterTokens)) } ?? ""
let configuredBody = configuredRange.map { compact(tokens(in: $0, from: adapterTokens)) } ?? ""
let loadBody = loadRange.map { compact(tokens(in: $0, from: adapterTokens)) } ?? ""
let canonicalUnconfigured = "staticfuncunconfigured()->StoreKitCommerceClient{returnStoreKitCommerceClient(configuration:StoreKitProductConfiguration(identifiers:[],primaryIdentifier:\"\"),reconciliation:UnconfiguredStoreKitReconciliation())}"
let canonicalConfigured = "staticfuncconfigured(configuration:StoreKitProductConfiguration,reconciliation:anyStoreKitReconciliation)->StoreKitCommerceClient{returnStoreKitCommerceClient(configuration:configuration,reconciliation:reconciliation)}"
if unconfiguredBody != canonicalUnconfigured {
    failures.append(Failure(
        path: adapterPath,
        token: unconfiguredRange.flatMap { tokens(in: $0, from: adapterTokens).first }
            ?? adapterTokens.first!,
        message: "unconfigured must directly return the canonical empty client expression"
    ))
}
if configuredBody != canonicalConfigured {
    failures.append(Failure(
        path: adapterPath,
        token: configuredRange.flatMap { tokens(in: $0, from: adapterTokens).first }
            ?? adapterTokens.first!,
        message: "configured must directly return a client forwarding its typed parameters"
    ))
}
let canonicalLoad = "funcloadOffering()async{guard!offeringLoadInFlightelse{return}offeringLoadInFlight=trueofferingRequestGeneration&+=1letrequestGeneration=offeringRequestGenerationdefer{ifrequestGeneration==offeringRequestGeneration{offeringLoadInFlight=false}}selectedProduct=nilemit(.offeringLoading)guardconfiguration.isUsableelse{emit(.offeringUnconfigured)return}do{letloadedProducts=tryawaitProduct.products(for:configuration.identifiers)guardrequestGeneration==offeringRequestGenerationelse{return}guardletproduct=loadedProducts.first(where:{$0.id==configuration.primaryIdentifier})else{emit(.productNotReturned)return}selectedProduct=productemit(.offeringReady(Self.offering(for:product)))reportOfferingApproval()}catch{guardrequestGeneration==offeringRequestGenerationelse{return}ifletfailure=Self.appleLoadFailure(error){emit(.offeringLoadFailed(failure))}else{emit(.offeringLoadUnknown)}}}"
if loadBody != canonicalLoad {
    failures.append(Failure(
        path: adapterPath,
        token: loadRange.flatMap { tokens(in: $0, from: adapterTokens).first }
            ?? adapterTokens.first!,
        message: "the product loader must preserve the canonical member-bound data flow"
    ))
}

let expectedAdapterTypeDeclarations: Set<String> = [
    "struct:StoreKitProductConfiguration", "struct:StoreKitPurchaseContext",
    "struct:StoreKitReconciliationTarget", "struct:StoreKitAuthenticatedTarget",
    "struct:StoreKitSignedEvidence", "enum:StoreKitReconciliationOutcome",
    "enum:StoreKitReconciliationTransientFailure", "struct:StoreKitReconciliationReceipt",
    "protocol:StoreKitReconciliation", "actor:UnconfiguredStoreKitReconciliation",
    "struct:StoreKitActionAuthorization", "enum:StoreKitRestoreResult",
    "enum:StoreKitEvidenceRetryResult", "enum:StoreKitCommerceEvent",
    "struct:StoreKitCommerceUpdate", "enum:StoreKitCommerceError",
    "enum:StoreKitReconciliationError", "class:StoreKitCommerceClient",
    "typealias:EventHandler", "typealias:ActionRevalidator", "typealias:ActionValidator",
    "struct:AuthenticatedSession", "struct:ProcessingEntry",
    "struct:RetainedProcessingResult", "struct:AcceptedDisposition",
    "struct:FinishKey", "enum:ContextFailure", "enum:ContextRefreshResult",
    "enum:ProcessingMode", "enum:VerificationQuality", "enum:ProcessingResult",
    "struct:ScanResult"
]
var adapterTypeDeclarations: Set<String> = []
for index in adapterTokens.indices where index + 1 < adapterTokens.count {
    guard let kind = word(adapterTokens[index]),
          ["struct", "class", "actor", "enum", "protocol", "typealias"].contains(kind),
          let name = word(adapterTokens[index + 1]) else { continue }
    adapterTypeDeclarations.insert("\(kind):\(name)")
}
if adapterTypeDeclarations != expectedAdapterTypeDeclarations {
    failures.append(Failure(
        path: adapterPath,
        token: adapterTokens.first!,
        message: "the adapter type declaration allowlist changed"
    ))
}

let declaredAdapterTypeNames = Set(adapterTypeDeclarations.compactMap {
    $0.split(separator: ":", maxSplits: 1).last.map(String.init)
})
let allowedExternalTypeNames: Set<String> = [
    "AppStore", "AppleOffering", "Array", "Bool", "CharacterSet", "CloudCheckFailure",
    "CloudCheckReason", "Date", "Element", "Equatable", "Error",
    "Foundation", "Hashable", "Int", "MainActor", "NSError",
    "NSURLErrorDomain", "NSUnderlyingErrorKey", "Never", "ProcessInfo",
    "Product", "S", "Self", "Sendable", "Sequence", "Set", "StoreKit",
    "String", "Subscription", "SubscriptionPeriod", "Task", "Transaction",
    "UIApplication", "UIKit", "UIWindowScene", "UInt64", "URLError", "UUID",
    "VerificationResult", "Void", "AppleProductLoadFailure"
]
let allowedExternalMemberChains: Set<String> = [
    "AppStore.showManageSubscriptions", "AppStore.sync",
    "CharacterSet.controlCharacters.contains",
    "ProcessInfo.processInfo.isiOSAppOnMac", "Product.SubscriptionPeriod",
    "Product.products", "S.Element", "Task.isCancelled", "Task.sleep",
    "Transaction.currentEntitlements", "Transaction.unfinished", "Transaction.updates",
    "UIApplication.shared.connectedScenes.compactMap", "UInt64.random",
    "URLError.dataNotAllowed.rawValue", "URLError.networkConnectionLost.rawValue",
    "URLError.notConnectedToInternet.rawValue"
]
for index in adapterTokens.indices {
    guard let name = word(adapterTokens[index]),
          name.first?.isUppercase == true else { continue }
    if !declaredAdapterTypeNames.contains(name) && !allowedExternalTypeNames.contains(name) {
        failures.append(Failure(
            path: adapterPath,
            token: adapterTokens[index],
            message: "unapproved executable type or API in the StoreKit adapter"
        ))
    }
    var memberIndex = index
    var chain = name
    while memberIndex + 2 < adapterTokens.count,
          adapterTokens[memberIndex + 1].spelling == ".",
          let member = word(adapterTokens[memberIndex + 2]) {
        chain += ".\(member)"
        memberIndex += 2
    }
    if memberIndex > index,
       !declaredAdapterTypeNames.contains(name), name != "Self",
       !allowedExternalMemberChains.contains(chain) {
        failures.append(Failure(
            path: adapterPath,
            token: adapterTokens[index],
            message: "unapproved executable member chain in the StoreKit adapter"
        ))
    }
}

let adapterCompact = compact(adapterTokens[...])
let requiredFragments = [
    "structStoreKitProductConfiguration:Sendable{letidentifiers:Set<String>letprimaryIdentifier:StringvarisUsable:Bool{!identifiers.isEmpty&&identifiers.contains(primaryIdentifier)}}",
    "privateletconfiguration:StoreKitProductConfiguration",
    "privateinit(configuration:StoreKitProductConfiguration,reconciliation:anyStoreKitReconciliation){self.configuration=configurationself.reconciliation=reconciliation}",
]
for fragment in requiredFragments where !adapterCompact.contains(fragment) {
    failures.append(Failure(
        path: adapterPath,
        token: adapterTokens.first!,
        message: "immutable configured construction boundary is not structurally provable"
    ))
}

func occurrenceCount(of needle: String, in source: String) -> Int {
    guard !needle.isEmpty else { return 0 }
    var count = 0
    var remainder = source[...]
    while let range = remainder.range(of: needle) {
        count += 1
        remainder = remainder[range.upperBound...]
    }
    return count
}

func requireCanonicalDeclaration(
    path: String,
    kind: String,
    name: String,
    owner: String,
    canonical: String,
    message: String
) {
    guard let source = sources[path] else {
        failures.append(Failure(
            path: path,
            token: Token(kind: .word(name), line: 1, column: 1),
            message: "missing source for \(message)"
        ))
        return
    }
    let matches = source.declarations.indices.filter { index in
        source.declarations[index].kind == kind
            && source.declarations[index].name == name
            && owningType(of: index, declarations: source.declarations)?.name == owner
    }
    guard matches.count == 1 else {
        failures.append(Failure(
            path: path,
            token: source.tokens.first!,
            message: "\(message) must have one parsed declaration"
        ))
        return
    }
    let declaration = source.declarations[matches[0]]
    let actual = compact(tokens(in: declaration.range, from: source.tokens))
    if actual != canonical {
        failures.append(Failure(
            path: path,
            token: tokens(in: declaration.range, from: source.tokens).first
                ?? source.tokens.first!,
            message: message
        ))
    }
}

func requireDeclarationOccurrence(
    path: String,
    kind: String,
    name: String,
    owner: String,
    fragment: String,
    count: Int,
    message: String
) {
    guard let source = sources[path] else { return }
    let matches = source.declarations.indices.filter { index in
        source.declarations[index].kind == kind
            && source.declarations[index].name == name
            && owningType(of: index, declarations: source.declarations)?.name == owner
    }
    guard matches.count == 1 else {
        failures.append(Failure(
            path: path,
            token: source.tokens.first!,
            message: "\(message) must have one parsed declaration"
        ))
        return
    }
    let declaration = source.declarations[matches[0]]
    let declarationSource = compact(tokens(in: declaration.range, from: source.tokens))
    if occurrenceCount(of: fragment, in: declarationSource) != count {
        failures.append(Failure(
            path: path,
            token: tokens(in: declaration.range, from: source.tokens).first
                ?? source.tokens.first!,
            message: message
        ))
    }
}

requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "authenticatedTargetEstablished(identityEpoch:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcauthenticatedTargetEstablished(identityEpoch:UInt64)async->StoreKitAuthenticatedTarget?{ifidentityEpoch!=self.identityEpoch{invalidateIdentity(newEpoch:identityEpoch)}guard(awaitrefreshContext(for:identityEpoch)).session!=nilelse{returnnil}startObservingUpdates(for:identityEpoch)awaitprocessExistingTransactions(identityEpoch:identityEpoch)guardletcurrent=session,current.identityEpoch==identityEpoch,identityEpoch==self.identityEpoch,current.context.target==identityTarget,current.targetGeneration==targetGenerationelse{returnnil}returnStoreKitAuthenticatedTarget(target:current.context.target,generation:current.targetGeneration)}",
    message: "target establishment must return only the current live post-scan session"
)
requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "updateRetryEligibility(for:result:quality:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcupdateRetryEligibility(foridentifier:UInt64,result:ProcessingResult,quality:VerificationQuality){switchresult{case.contextFailedwherequality==.verified,.evidencePending,.acceptedAwaitingUsable:updateRetryableEvidence{identifiersin_=identifiers.insert(identifier)}case.contextFailed,.unverified,.reconciled,.acceptedStableFailure,.conflict,.evidenceFailed:updateRetryableEvidence{identifiersinidentifiers.remove(identifier)}case.irrelevant:break}}",
    message: "retry eligibility must survive context failure and clear only on terminal outcomes"
)
requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "reconcileRetryableEvidence(withUnfinished:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcreconcileRetryableEvidence(withUnfinishedidentifiers:Set<UInt64>){updateRetryableEvidence{retryableinretryable.formIntersection(identifiers)}}",
    message: "completed unfinished scans must remove evidence no longer reported by StoreKit"
)
requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "updateRetryableEvidence(_:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcupdateRetryableEvidence(_mutation:(inoutSet<UInt64>)->Void){letwasAvailable=!retryableUnfinishedTransactionIDs.isEmptymutation(&retryableUnfinishedTransactionIDs)letisAvailable=!retryableUnfinishedTransactionIDs.isEmptyguardwasAvailable!=isAvailableelse{return}emit(.retryEvidenceAvailabilityChanged(isAvailable),epoch:identityEpoch)}",
    message: "retry eligibility mutations must publish identity-scoped availability after mutation"
)
requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "retryUnfinishedEvidence(identityEpoch:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcretryUnfinishedEvidence(identityEpoch:UInt64)async{guardletoperation=beginUserOperation()else{return}defer{endUserOperation(operation)}emit(.evidenceRetryStarted,epoch:identityEpoch)guardidentityEpoch==self.identityEpochelse{return}startObservingUpdates(for:identityEpoch)varresults:[UInt64:ScanResult]=[:]varunfinishedTransactionIDs:Set<UInt64>=[]forawaitresultinTransaction.unfinished{guardidentityEpoch==self.identityEpochelse{return}unfinishedTransactionIDs.insert(Self.transactionID(result))awaitprocessScanObservation(result,reason:.manualRetry,identityEpoch:identityEpoch,mode:.explicitPendingRetry,results:&results)}guardidentityEpoch==self.identityEpochelse{return}reconcileRetryableEvidence(withUnfinished:unfinishedTransactionIDs)emit(.evidenceRetryFinished(Self.aggregateEvidenceRetry(results.values.map(\\.result))),epoch:identityEpoch)}",
    message: "explicit evidence retry must reconcile retained IDs only after a complete unfinished scan"
)
requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "restore(identityEpoch:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcrestore(identityEpoch:UInt64)async{guardletoperation=beginUserOperation()else{return}defer{endUserOperation(operation)}emit(.restoring,epoch:identityEpoch)guardidentityEpoch==self.identityEpochelse{return}do{tryawaitAppStore.sync()guardoperation==activeUserOperation,identityEpoch==self.identityEpochelse{return}varresults:[UInt64:ScanResult]=[:]varunfinishedTransactionIDs:Set<UInt64>=[]forawaitresultinTransaction.unfinished{guardidentityEpoch==self.identityEpochelse{return}unfinishedTransactionIDs.insert(Self.transactionID(result))awaitprocessScanObservation(result,reason:.restore,identityEpoch:identityEpoch,results:&results)}guardoperation==activeUserOperation,identityEpoch==self.identityEpochelse{return}reconcileRetryableEvidence(withUnfinished:unfinishedTransactionIDs)forawaitresultinTransaction.currentEntitlements{guardidentityEpoch==self.identityEpochelse{return}awaitprocessScanObservation(result,reason:.restore,identityEpoch:identityEpoch,results:&results)}emit(.restoreFinished(Self.aggregateRestore(results.values.map(\\.result))),epoch:identityEpoch)}catch{emit(.failed,epoch:identityEpoch)}}",
    message: "restore must reconcile retained IDs only after its epoch-correct complete unfinished scan"
)
requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "processExistingTransactions(identityEpoch:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcprocessExistingTransactions(identityEpoch:UInt64)async{varresults:[UInt64:ScanResult]=[:]varunfinishedTransactionIDs:Set<UInt64>=[]forawaitresultinTransaction.unfinished{guardidentityEpoch==self.identityEpochelse{return}unfinishedTransactionIDs.insert(Self.transactionID(result))awaitprocessScanObservation(result,reason:.foreground,identityEpoch:identityEpoch,results:&results)}guardidentityEpoch==self.identityEpochelse{return}reconcileRetryableEvidence(withUnfinished:unfinishedTransactionIDs)forawaitresultinTransaction.currentEntitlements{guardidentityEpoch==self.identityEpochelse{return}awaitprocessScanObservation(result,reason:.foreground,identityEpoch:identityEpoch,results:&results)}}",
    message: "foreground transaction processing must reconcile retained IDs after a complete unfinished scan"
)
requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "retain(_:for:epoch:quality:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcretain(_result:ProcessingResult,foridentifier:UInt64,epoch:UInt64,quality:VerificationQuality){guardepoch==identityEpoch,result.shouldRetainelse{return}ifletretained=retainedProcessingResults[identifier],retained.identityEpoch==epoch,retained.quality==.verified,quality==.unverified{return}updateRetryEligibility(for:identifier,result:result,quality:quality)retainedProcessingResults[identifier]=RetainedProcessingResult(identityEpoch:epoch,quality:quality,result:result)}",
    message: "retained processing results must update retry eligibility through the guarded transition"
)
requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "retainAcceptedDisposition(_:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcretainAcceptedDisposition(_disposition:AcceptedDisposition){guarddisposition.identityEpoch==identityEpochelse{return}updateRetryableEvidence{identifiersin_=identifiers.insert(disposition.transactionID)}retainedProcessingResults[disposition.transactionID]=RetainedProcessingResult(identityEpoch:disposition.identityEpoch,quality:disposition.quality,result:.acceptedAwaitingUsable(disposition))}",
    message: "accepted unfinished evidence must remain retryable until terminal resolution"
)
requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "identityLost(newEpoch:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcidentityLost(newEpoch:UInt64){invalidateIdentity(newEpoch:newEpoch)}",
    message: "identity loss must use the canonical identity invalidation path"
)
requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "invalidateIdentity(newEpoch:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcinvalidateIdentity(newEpoch:UInt64){identityEpoch=newEpochcontextRequestGeneration&+=1appliedContextGeneration=contextRequestGenerationtargetGeneration&+=1session=nilidentityTarget=nilactiveUserOperation=nilupdatesTask?.cancel()updatesTask=nilforentryinprocessingTasks.values{entry.task.cancel()}processingTasks.removeAll()retainedProcessingResults.removeAll()updateRetryableEvidence{$0.removeAll()}finishStarted.removeAll()reportOfferingApproval()}",
    message: "identity invalidation must clear all identity-scoped retained evidence"
)
requireCanonicalDeclaration(
    path: adapterPath,
    kind: "func_decl",
    name: "rejectChangedIdentityTarget(expectedEpoch:)",
    owner: "StoreKitCommerceClient",
    canonical: "funcrejectChangedIdentityTarget(expectedEpoch:UInt64){guardexpectedEpoch==identityEpochelse{return}session=nilidentityTarget=niltargetGeneration&+=1activeUserOperation=nilupdatesTask?.cancel()updatesTask=nilforentryinprocessingTasks.values{entry.task.cancel()}processingTasks.removeAll()retainedProcessingResults.removeAll()updateRetryableEvidence{$0.removeAll()}finishStarted.removeAll()reportOfferingApproval()emit(.reconciliationFailed(.authentication),epoch:expectedEpoch)}",
    message: "identity target change must clear all identity-scoped retained evidence"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "loadedOfferingIsReady()",
    owner: "CloudAccountModel",
    canonical: "funcloadedOfferingIsReady()->Bool{lastOffering!=nil}",
    message: "checkout readiness must use the durable loaded offering"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "evidenceRetryIsAllowed()",
    owner: "CloudAccountModel",
    canonical: "funcevidenceRetryIsAllowed()->Bool{state.identity.isSignedIn&&commerce.isConfigured&&retryEvidenceAvailable}",
    message: "evidence retry must use the observable identity-scoped availability model"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "setRetryEvidenceAvailability(_:)",
    owner: "CloudAccountModel",
    canonical: "funcsetRetryEvidenceAvailability(_available:Bool){guardretryEvidenceAvailable!=availableelse{return}objectWillChange.send()retryEvidenceAvailable=available}",
    message: "retry availability changes must invalidate the rendered account actions"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "checkoutIsAllowed()",
    owner: "CloudAccountModel",
    canonical: "funccheckoutIsAllowed()->Bool{guardstate.identity.isSignedIn,loadedOfferingIsReady(),offeringApproved,letpolicy=latestAuthoritativePolicyelse{returnfalse}returnpolicy.configured&&policy.canCheckout&&!policy.reviewRequired}",
    message: "checkout must require the durable offering and fresh server-authoritative policy"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "invalidateLoadedOffering(with:)",
    owner: "CloudAccountModel",
    canonical: "funcinvalidateLoadedOffering(withobservation:AppleCommerceObservation){lastOffering=nilsetApple(observation)}",
    message: "every offering load failure must invalidate the durable offering"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "clearResolvedRestoreNotice()",
    owner: "CloudAccountModel",
    canonical: "funcclearResolvedRestoreNotice(){switchstate.apple{case.restoreEvidencePending,.restoreAcceptedAwaitingUsable:state.apple=stableOfferingObservationdefault:return}}",
    message: "successful evidence continuation must clear only its stale restore notices"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "clearResolvedPendingNotice(for:)",
    owner: "CloudAccountModel",
    canonical: "funcclearResolvedPendingNotice(forreason:CloudCheckReason){guardreason==.appleUpdateelse{return}ifcase.pending=state.apple{state.apple=stableOfferingObservation}}",
    message: "an accepted transaction update must clear only the pending Apple notice"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "recordStableEvidenceFailure(transactionID:failure:)",
    owner: "CloudAccountModel",
    canonical: "funcrecordStableEvidenceFailure(transactionID:UInt64,failure:CloudCheckFailure){letreplacedFailure=state.transactionEvidenceFailures.updateValue(failure,forKey:transactionID)ifreplacedFailure==.verification,failure!=.verification,case.verificationFailed=state.apple,!state.transactionEvidenceFailures.values.contains(.verification){state.apple=stableOfferingObservation}recordRefreshFailure(failure)}",
    message: "canonical source must retire a replaced transaction verification notice only after sibling verification failures are absent"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "clearResolvedStableEvidenceFailure(transactionID:)",
    owner: "CloudAccountModel",
    canonical: "funcclearResolvedStableEvidenceFailure(transactionID:UInt64){letresolvedFailure=state.transactionEvidenceFailures.removeValue(forKey:transactionID)guardresolvedFailure==.verification,case.verificationFailed=state.apple,!state.transactionEvidenceFailures.values.contains(.verification)else{return}state.apple=stableOfferingObservation}",
    message: "resolved evidence must clear only its matching Apple verification notice after sibling failures resolve"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "clearIdentityScopedState()",
    owner: "CloudAccountModel",
    canonical: "funcclearIdentityScopedState(){cancelUserOperation()ifletconfirmation=purchaseConfirmation{_=replaceConfirmation(token:confirmation.token,with:stableOfferingObservation)}switchstate.apple{case.subscribing,.restoring,.verificationFailed:state.apple=lastOffering.map(AppleCommerceObservation.offeringReady)??.offeringUnconfigureddefault:break}lastReceived=nilcommerceTarget=nilcommerceTargetGeneration=nilcommerceTargetEstablishmentEpoch=nilretryEvidenceAvailable=falsepolicyGeneration&+=1offeringApproved=falsequeuedRefreshReason=nilstate.transactionEvidenceFailures.removeAll()state.reconciliation=.idle}",
    message: "canonical source must retire identity-scoped Apple activity and verification notices before clearing their provenance"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "establishCommerceTarget(epoch:)",
    owner: "CloudAccountModel",
    canonical: "funcestablishCommerceTarget(epoch:UInt64)async{guardcommerce.isConfigured,state.identity.isSignedIn,epoch==identityEpoch,commerceTarget==nil,commerceTargetEstablishmentEpoch!=epochelse{return}commerceTargetEstablishmentEpoch=epochdefer{ifcommerceTargetEstablishmentEpoch==epoch{commerceTargetEstablishmentEpoch=nil}}guardletcontext=awaitcommerce.authenticatedTargetEstablished(identityEpoch:epoch),state.identity.isSignedIn,epoch==identityEpoch,commerceTarget==nilelse{return}commerceTarget=context.targetcommerceTargetGeneration=context.generationstate.identity=.signedIn(accountLabel:context.target.accountDisplayLabel)}",
    message: "target adoption must be signed-in, same-epoch, absent-target, and single-flight"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "refresh(reason:)",
    owner: "CloudAccountModel",
    canonical: "funcrefresh(reason:CloudCheckReason)async->Bool{guardstate.identity.isSignedInelse{returnfalse}ifrefreshInFlight{queuedRefreshReason=reasonawaitwithCheckedContinuation{continuationinrefreshWaiters.append(continuation)}returncurrentAuthorization!=nil}refreshInFlight=truedefer{finishRefreshLifecycle()}letrefreshEpoch=identityEpochvarnextReason:CloudCheckReason?=reasonvarlatestSucceeded=falsevarremainingDrainCount=Self.maximumRefreshDrainCountwhileremainingDrainCount>0,letcurrentReason=nextReason{remainingDrainCount-=1queuedRefreshReason=nillatestSucceeded=awaitperformRefresh(reason:currentReason)guardrefreshEpoch==identityEpoch,state.identity.isSignedInelse{break}awaitestablishCommerceTarget(epoch:refreshEpoch)guardrefreshEpoch==identityEpoch,state.identity.isSignedInelse{break}nextReason=queuedRefreshReason}returnnextReason==nil&&latestSucceeded}",
    message: "payment refresh and target scanning must share the bounded, epoch-correct drain"
)
requireCanonicalDeclaration(
    path: accountPath,
    kind: "func_decl",
    name: "finishRefreshLifecycle()",
    owner: "CloudAccountModel",
    canonical: "funcfinishRefreshLifecycle(){refreshInFlight=falseifletreason=queuedRefreshReason{queuedRefreshReason=nilTask{_=awaitrefresh(reason:reason)}return}letwaiters=refreshWaitersrefreshWaiters.removeAll()forwaiterinwaiters{waiter.resume()}}",
    message: "a capped refresh drain must hand off queued work before releasing waiters"
)
requireCanonicalDeclaration(
    path: accountViewPath,
    kind: "func_decl",
    name: "actionSectionContent()",
    owner: "CloudAccountView",
    canonical: "funcactionSectionContent()->someView{Section(\"+\"){ActionButton(\"+\",systemImage:\"+\",action:actions.subscribe).accessibilityHint(\"+\")ActionButton(\"+\",systemImage:\"+\",action:actions.manage).accessibilityHint(\"+\")ActionButton(\"+\",systemImage:\"+\",action:actions.retryCloud)ActionButton(\"+\",systemImage:\"+\",action:actions.retryEvidence).accessibilityHint(\"+\")ActionButton(\"+\",systemImage:\"+\",action:actions.restore).accessibilityHint(\"+\")}}",
    message: "the general actions UI must keep retained evidence retry visibly reachable"
)
requireCanonicalDeclaration(
    path: accountViewPath,
    kind: "func_decl",
    name: "actionButtonBody()",
    owner: "ActionButton",
    canonical: "funcactionButtonBody()->someView{Button{action?()}label:{ifletsystemImage{Label(title,systemImage:systemImage)}else{Text(title)}}.disabled(action==nil)}",
    message: "action buttons must be disabled exactly when their modeled action is absent"
)

guard let accountSource = sources[accountPath] else {
    fatalError("missing Cloud account source")
}
let accountCompact = compact(accountSource.tokens[...])
if occurrenceCount(
    of: "privatestaticletmaximumRefreshDrainCount=3",
    in: accountCompact
) != 1 || occurrenceCount(
    of: "awaitestablishCommerceTarget(",
    in: accountCompact
) != 1 || occurrenceCount(
    of: "whilerefreshInFlight",
    in: accountCompact
) != 0 {
    failures.append(Failure(
        path: accountPath,
        token: accountSource.tokens.first!,
        message: "target establishment must remain inside the capped non-polling refresh drain"
    ))
}
requireDeclarationOccurrence(
    path: accountPath,
    kind: "func_decl",
    name: "commerceActions()",
    owner: "CloudAccountModel",
    fragment: "retryEvidence:evidenceRetryIsAllowed()?{[weakself]inself?.startEvidenceRetry()}:nil",
    count: 1,
    message: "CloudCommerceActions must map retry evidence to the modeled retry handler"
)
requireDeclarationOccurrence(
    path: accountPath,
    kind: "func_decl",
    name: "commerceActions()",
    owner: "CloudAccountModel",
    fragment: "retryEvidence:",
    count: 1,
    message: "CloudCommerceActions must contain exactly one retry evidence mapping"
)
requireDeclarationOccurrence(
    path: accountPath,
    kind: "func_decl",
    name: "receive(_:)",
    owner: "CloudAccountModel",
    fragment: "caselet.retryEvidenceAvailabilityChanged(available):setRetryEvidenceAvailability(available)",
    count: 1,
    message: "commerce retry availability updates must flow into the observable account model"
)
requireDeclarationOccurrence(
    path: accountPath,
    kind: "func_decl",
    name: "receive(_:)",
    owner: "CloudAccountModel",
    fragment: "case.reconciled:clearResolvedRestoreNotice()Task{_=awaitrefresh(reason:.manualRetry)}",
    count: 1,
    message: "reconciled evidence retry must clear a stale restore continuation notice"
)
requireDeclarationOccurrence(
    path: accountPath,
    kind: "func_decl",
    name: "receive(_:)",
    owner: "CloudAccountModel",
    fragment: "caselet.accepted(reason):clearResolvedRestoreNotice()clearResolvedPendingNotice(for:reason)state.reconciliation=.awaitingServer(lastReceived:lastReceived)",
    count: 1,
    message: "accepted evidence continuation must clear only its resolved presentation notices"
)
requireDeclarationOccurrence(
    path: accountPath,
    kind: "func_decl",
    name: "receive(_:)",
    owner: "CloudAccountModel",
    fragment: "caselet.stableEvidenceResolved(transactionID):clearResolvedStableEvidenceFailure(transactionID:transactionID)",
    count: 1,
    message: "stable evidence resolution must use the transaction-specific notice transition"
)
requireDeclarationOccurrence(
    path: accountPath,
    kind: "func_decl",
    name: "clearIdentityScopedState()",
    owner: "CloudAccountModel",
    fragment: "retryEvidenceAvailable=false",
    count: 1,
    message: "identity loss must clear modeled retry availability"
)
let accountViewCompact = compact(sources[accountViewPath]!.tokens[...])
if occurrenceCount(of: "varactionSection:someView{actionSectionContent()}", in: accountViewCompact) != 1 {
    failures.append(Failure(
        path: accountViewPath,
        token: sources[accountViewPath]!.tokens.first!,
        message: "the actions section must directly render its structurally guarded content"
    ))
}
if occurrenceCount(
    of: "varactions:CloudCommerceActions{commerceActions()}",
    in: accountCompact
) != 1 {
    failures.append(Failure(
        path: accountPath,
        token: accountSource.tokens.first!,
        message: "the published commerce actions must directly use the guarded mapping"
    ))
}
if occurrenceCount(of: "varbody:someView{actionButtonBody()}", in: accountViewCompact) != 1 {
    failures.append(Failure(
        path: accountViewPath,
        token: sources[accountViewPath]!.tokens.first!,
        message: "ActionButton body must directly render its guarded conditional enablement"
    ))
}
for fragment in [
    "case.offeringLoading:invalidateLoadedOffering(with:.offeringLoading)",
    "case.offeringUnconfigured:invalidateLoadedOffering(with:.offeringUnconfigured)",
    "case.productNotReturned:invalidateLoadedOffering(with:.productNotReturned)",
    "caselet.offeringLoadFailed(failure):invalidateLoadedOffering(with:.offeringLoadFailed(failure))",
    "case.offeringLoadUnknown:invalidateLoadedOffering(with:.offeringLoadUnknown)",
] where occurrenceCount(of: fragment, in: accountCompact) != 1 {
    failures.append(Failure(
        path: accountPath,
        token: accountSource.tokens.first!,
        message: "all offering load outcomes must use the invalidating transition"
    ))
}
if occurrenceCount(of: "lastOffering=", in: accountCompact) != 3
    || occurrenceCount(of: "lastOffering=nil", in: accountCompact) != 1
    || occurrenceCount(of: "lastOffering=offering", in: accountCompact) != 2 {
    failures.append(Failure(
        path: accountPath,
        token: accountSource.tokens.first!,
        message: "durable offering assignments changed outside the guarded load transitions"
    ))
}

if occurrenceCount(of: "retryableUnfinishedTransactionIDs", in: adapterCompact) != 4
    || occurrenceCount(of: "retryEvidenceAvailabilityChanged", in: adapterCompact) != 2
    || occurrenceCount(of: "invalidateIdentity(newEpoch:", in: adapterCompact) != 3 {
    failures.append(Failure(
        path: adapterPath,
        token: adapterTokens.first!,
        message: "retained evidence or identity invalidation gained an unguarded mutation path"
    ))
}
requireDeclarationOccurrence(
    path: adapterPath,
    kind: "func_decl",
    name: "processCoalesced(_:reason:identityEpoch:mode:)",
    owner: "StoreKitCommerceClient",
    fragment: "caselet.acceptedAwaitingUsable(disposition):acceptedDisposition=dispositioncase.contextFailed,.evidencePending:retainedProcessingResults[identifier]=nil",
    count: 1,
    message: "explicit retry must preserve accepted receipts while reattempting continuation"
)
requireDeclarationOccurrence(
    path: adapterPath,
    kind: "func_decl",
    name: "processCoalesced(_:reason:identityEpoch:mode:)",
    owner: "StoreKitCommerceClient",
    fragment: "caselet.acceptedAwaitingUsable(disposition)whereincomingQuality==.verified:acceptedDisposition=dispositiondefault:returnretained.result",
    count: 1,
    message: "observations must preserve accepted receipts while reattempting continuation"
)
for mutation in [
    "configuration.identifiers=", "configuration.primaryIdentifier=",
    "configuration.identifiers.insert(", "configuration.identifiers.remove(",
    "configuration.identifiers.update("
] where adapterCompact.contains(mutation) {
    failures.append(Failure(
        path: adapterPath,
        token: adapterTokens.first!,
        message: "StoreKit product configuration assignment or mutation is forbidden"
    ))
}

for (path, source) in sources {
    let sourceTokens = source.tokens
    for index in sourceTokens.indices {
        guard let name = word(sourceTokens[index]) else { continue }
        let next = index + 1 < sourceTokens.count ? sourceTokens[index + 1].spelling : ""
        let previous = index > 0 ? sourceTokens[index - 1].spelling : ""

        if name == "StoreKitProductConfiguration", next == "(" {
            if path != adapterPath || unconfiguredRange?.contains(sourceTokens[index]) != true {
                failures.append(Failure(
                    path: path,
                    token: sourceTokens[index],
                    message: "configuration construction is limited to the canonical empty return expression"
                ))
            }
        }
        if name == "StoreKitCommerceClient", next == "(" {
            let inFactory = unconfiguredRange?.contains(sourceTokens[index]) == true
                || configuredRange?.contains(sourceTokens[index]) == true
            if path != adapterPath || !inFactory {
                failures.append(Failure(
                    path: path,
                    token: sourceTokens[index],
                    message: "client construction is limited to the two canonical return expressions"
                ))
            }
        }
        if name == "configured", next == "(", previous != "func" {
            failures.append(Failure(
                path: path,
                token: sourceTokens[index],
                message: "configured factory invocation is forbidden in production source"
            ))
        }
        if name == "configured", previous == "." {
            let base = index >= 2 ? word(sourceTokens[index - 2]) : nil
            if base == nil || base == "StoreKitCommerceClient" {
                failures.append(Failure(
                    path: path,
                    token: sourceTokens[index],
                    message: "configured factory member references and inferred aliases are forbidden"
                ))
            }
        }
        if guardedTypes.contains(name), next == ".",
           index + 2 < sourceTokens.count,
           word(sourceTokens[index + 2]) == "self" {
            failures.append(Failure(
                path: path,
                token: sourceTokens[index],
                message: "guarded metatype references and aliases are forbidden"
            ))
        }
        if name == "init", next == "(", previous == "." {
            let explicitlyGuarded = index >= 2
                && ["StoreKitProductConfiguration", "StoreKitCommerceClient"]
                    .contains(word(sourceTokens[index - 2]) ?? "")
            let contextuallyGuarded = source.declarations.contains { declaration in
                guard declaration.range.contains(sourceTokens[index]) else { return false }
                let declarationTokens = tokens(in: declaration.range, from: sourceTokens)
                return declarationTokens.contains {
                    ["StoreKitProductConfiguration", "StoreKitCommerceClient"]
                        .contains(word($0) ?? "")
                }
            }
            if explicitlyGuarded || contextuallyGuarded {
                failures.append(Failure(
                    path: path,
                    token: sourceTokens[index],
                    message: "shorthand guarded-boundary construction is forbidden"
                ))
            }
        }
        if ["productIDs", "productIdentifier", "productIdentifiers"].contains(name) {
            failures.append(Failure(
                path: path,
                token: sourceTokens[index],
                message: "unapproved StoreKit product identifier spelling"
            ))
        }
        if name == "products" {
            let isAPI = index >= 2
                && word(sourceTokens[index - 2]) == "Product"
                && sourceTokens[index - 1].spelling == "."
            let close = index + 1 < sourceTokens.count
                ? matchingParen(in: sourceTokens, open: index + 1)
                : nil
            let canonical = close.map {
                compact(sourceTokens[(index - 2)...$0])
                    == "Product.products(for:configuration.identifiers)"
            } ?? false
            if path != adapterPath || !isAPI || !canonical
                || loadRange?.contains(sourceTokens[index]) != true {
                failures.append(Failure(
                    path: path,
                    token: sourceTokens[index],
                    message: "StoreKit product loading must use the immutable configuration in its parsed loader scope"
                ))
            } else {
                productLoads.append((path, sourceTokens[index]))
            }
        }
        if name == "productID" {
            let start = index >= 10 ? index - 10 : 0
            let end = min(sourceTokens.count, index + 2)
            let context = compact(sourceTokens[start..<end])
            let membership = context.hasSuffix(
                "configuration.identifiers.contains(transaction.productID)"
            ) || context.hasSuffix(
                "approvedIdentifiers.contains(transaction.productID)"
            )
            let processScope = source.declarations.indices.contains { declarationIndex in
                let declaration = source.declarations[declarationIndex]
                return declaration.kind == "func_decl"
                    && [
                        "process(_:reason:identityEpoch:)",
                        "continueAccepted(_:disposition:reason:)"
                    ].contains(declaration.name)
                    && declaration.range.contains(sourceTokens[index])
                    && owningType(of: declarationIndex, declarations: source.declarations)?.name
                        == "StoreKitCommerceClient"
            }
            if path != adapterPath || !membership || !processScope {
                failures.append(Failure(
                    path: path,
                    token: sourceTokens[index],
                    message: "transaction productID may appear only in parsed configured membership checks"
                ))
            }
        }
    }
}

if storeKitImports != 1 {
    failures.append(Failure(
        path: adapterPath,
        token: Token(kind: .word("StoreKit"), line: 1, column: 1),
        message: "exactly one canonical StoreKit import is required"
    ))
}
if adapterImports != ["Foundation", "StoreKit", "UIKit"] {
    failures.append(Failure(
        path: adapterPath,
        token: adapterTokens.first!,
        message: "the StoreKit adapter import allowlist changed"
    ))
}
if mainDeclarations.count != 1
    || mainDeclarations[0].path != rootPath
    || mainDeclarations[0].name != "LastDBCloudApp" {
    let marker = mainDeclarations.first
    failures.append(Failure(
        path: marker?.path ?? rootPath,
        token: marker?.token ?? Token(kind: .word("main"), line: 1, column: 1),
        message: "production source must have one canonical @main app declaration"
    ))
}
for name in ["LastDBCloudApp", "LastDBCloudRootView", "LiveAccountRootView", "AccountTabs"] {
    let matches = sources.flatMap { path, source in
        source.declarations.filter {
            $0.kind == "struct_decl" && $0.name == name
        }.map { _ in path }
    }
    if matches != [rootPath] {
        failures.append(Failure(
            path: matches.first ?? rootPath,
            token: sources[matches.first ?? rootPath]?.tokens.first
                ?? Token(kind: .word(name), line: 1, column: 1),
            message: "canonical production root declarations must be unique and live"
        ))
    }
}
if productLoads.count != 1 {
    failures.append(Failure(
        path: adapterPath,
        token: Token(kind: .word("Product"), line: 1, column: 1),
        message: "the parsed StoreKit product loader must be unique"
    ))
}

if let root = sources[rootPath] {
    let requiredRootDeclarations: [(String, String)] = [
        ("LastDBCloudApp", "structLastDBCloudApp:App{varbody:someScene{WindowGroup{LastDBCloudRootView()}}}"),
        ("LastDBCloudRootView", "structLastDBCloudRootView:View{varbody:someView{LiveAccountRootView()}}"),
        ("LiveAccountRootView", "structLiveAccountRootView:View{@StateObjectprivatevaraccount=CloudAccountModel(commerce:.unconfigured())@StateObjectprivatevarcatalog:CompatibleAppCatalogModelinit(catalogSource:CompatibleAppCatalogSource?=CloudAccountClient.productionCatalogSource()){_catalog=StateObject(wrappedValue:CompatibleAppCatalogModel(source:catalogSource))}varbody:someView{AccountTabs(state:account.state,actions:account.actions,databaseSync:.unconfigured,catalogState:catalog.state,catalogActions:catalog.actions).task{awaitcatalog.load()}}}"),
        ("AccountTabs", "structAccountTabs:View{privateenumTab:Hashable{casecloudcasesynccaseapps}letstate:CloudCommerceStateletactions:CloudCommerceActionsletdatabaseSync:DatabaseSyncStateletcatalogState:CompatibleAppCatalogStateletcatalogActions:CompatibleAppActions@StateprivatevarselectedTab:Tabinit(state:CloudCommerceState,actions:CloudCommerceActions,databaseSync:DatabaseSyncState,catalogState:CompatibleAppCatalogState,catalogActions:CompatibleAppActions){self.state=stateself.actions=actionsself.databaseSync=databaseSyncself.catalogState=catalogStateself.catalogActions=catalogActions_selectedTab=State(initialValue:.cloud)}varbody:someView{TabView(selection:$selectedTab){CloudAccountView(state:state,actions:actions).tabItem{Label(\"+\",systemImage:\"+\")}.tag(Tab.cloud)DatabaseSyncView(state:databaseSync).tabItem{Label(\"+\",systemImage:\"+\")}.tag(Tab.sync)CompatibleAppsView(state:catalogState,actions:catalogActions).tabItem{Label(\"+\",systemImage:\"+\")}.tag(Tab.apps)}}}")
    ]
    for (name, canonical) in requiredRootDeclarations {
        let matches = root.declarations.indices.filter {
            root.declarations[$0].kind == "struct_decl"
                && root.declarations[$0].name == name
        }
        let body = matches.first.map {
            compact(tokens(in: root.declarations[$0].range, from: root.tokens))
        } ?? ""
        if matches.count != 1 || body != canonical {
            failures.append(Failure(
                path: rootPath,
                token: root.tokens.first!,
                message: "the @main-to-account-tabs rendered-root chain must remain canonical"
            ))
        }
    }
    let mainMarkers = root.tokens.indices.filter { index in
        index + 2 < root.tokens.count
            && root.tokens[index].spelling == "@"
            && word(root.tokens[index + 1]) == "main"
            && word(root.tokens[index + 2]) == "struct"
    }
    if mainMarkers.count != 1
        || word(root.tokens[mainMarkers[0] + 3]) != "LastDBCloudApp" {
        failures.append(Failure(
            path: rootPath,
            token: root.tokens.first!,
            message: "the unique @main declaration must be the canonical app root"
        ))
    }
    let liveRoots = root.declarations.indices.filter {
        root.declarations[$0].kind == "struct_decl"
            && root.declarations[$0].name == "LiveAccountRootView"
    }
    let liveRoot = liveRoots.first
    let liveMembers = root.declarations.indices.filter {
        root.declarations[$0].parent == liveRoot
    }
    let accountDeclarations = liveMembers.filter {
        root.declarations[$0].kind == "var_decl"
            && root.declarations[$0].name == "account"
    }
    let bodyDeclarations = liveMembers.filter {
        root.declarations[$0].kind == "var_decl"
            && root.declarations[$0].name == "body"
    }
    let rootBody = liveRoot.map {
        compact(tokens(in: root.declarations[$0].range, from: root.tokens))
    } ?? ""
    let canonicalRoot = "structLiveAccountRootView:View{@StateObjectprivatevaraccount=CloudAccountModel(commerce:.unconfigured())@StateObjectprivatevarcatalog:CompatibleAppCatalogModelinit(catalogSource:CompatibleAppCatalogSource?=CloudAccountClient.productionCatalogSource()){_catalog=StateObject(wrappedValue:CompatibleAppCatalogModel(source:catalogSource))}varbody:someView{AccountTabs(state:account.state,actions:account.actions,databaseSync:.unconfigured,catalogState:catalog.state,catalogActions:catalog.actions).task{awaitcatalog.load()}}}"
    if liveRoots.count != 1 || accountDeclarations.count != 1
        || bodyDeclarations.count != 1 || rootBody != canonicalRoot {
        failures.append(Failure(
            path: rootPath,
            token: root.tokens.first!,
            message: "the parsed production root must render its unique canonical unconfigured account model"
        ))
    }
}

if !failures.isEmpty {
    for failure in failures {
        FileHandle.standardError.write(Data(
            "\(failure.path):\(failure.token.line):\(failure.token.column): \(failure.message)\n".utf8
        ))
    }
    exit(1)
}
SWIFT

approved_repository_files="$(cat <<'FILES'
.ci-layer.toml
.github/dependabot.yml
.github/workflows/ci.yml
.github/workflows/generated-evidence.yml
.github/workflows/testflight.yml
.gitignore
AGENTS.md
CONTRIBUTING.md
LICENSE
LastDBCloud.xcodeproj/project.pbxproj
LastDBCloud.xcodeproj/xcshareddata/xcschemes/LastDBCloud.xcscheme
LastDBCloud/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
LastDBCloud/Assets.xcassets/AppIcon.appiconset/Contents.json
LastDBCloud/Assets.xcassets/Contents.json
LastDBCloud/CloudAccountClient.swift
LastDBCloud/CloudAccountView.swift
LastDBCloud/CloudCommerceState.swift
LastDBCloud/CompatibleAppCatalog.swift
LastDBCloud/CompatibleAppHandoff.swift
LastDBCloud/CompatibleAppsView.swift
LastDBCloud/DatabaseSyncState.swift
LastDBCloud/DatabaseSyncView.swift
LastDBCloud/LastDBCloudApp.swift
LastDBCloud/PrivacyInfo.xcprivacy
LastDBCloud/StoreKitCommerceClient.swift
README.md
SECURITY.md
scripts/simulator-proof.sh
scripts/source-checks.sh
scripts/testflight.sh
FILES
)"
unapproved_storekit_resources=()
for file in "${repository_files[@]}"; do
  if ! grep -Fxq -- "$file" <<<"$approved_repository_files"; then
    unapproved_storekit_resources+=("$file")
  fi
  lowercase_file="$(LC_ALL=C tr '[:upper:]' '[:lower:]' <<<"$file")"
  case "$lowercase_file" in
    *.storekit|*.xcstrings|*.xml|*.txt|*.strings|*.stringsdict)
      unapproved_storekit_resources+=("$file")
      ;;
  esac
  case "$file" in
    LastDBCloud/*.swift|LastDBCloud/PrivacyInfo.xcprivacy|\
    LastDBCloud/Assets.xcassets/Contents.json|\
    LastDBCloud/Assets.xcassets/AppIcon.appiconset/Contents.json|\
    LastDBCloud/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png) ;;
    LastDBCloud/*)
      unapproved_storekit_resources+=("$file")
      ;;
  esac
  case "$file" in
    *.swift|*.md|*.sh) ;;
    *)
      case "$lowercase_file" in
        *storekit*|*subscription*|*product*)
          unapproved_storekit_resources+=("$file")
          ;;
      esac
      ;;
  esac
  case "$lowercase_file" in
    *.plist|*.xcprivacy|*.pbxproj|*.xcscheme|*.xcconfig|*.entitlements|*.json|\
    *.yaml|*.yml|*.toml|*.env|*.config|*.storekit|*.xcstrings|*.xml|*.txt|\
    *.strings|*.stringsdict)
      case "$file" in
        .ci-layer.toml|.github/dependabot.yml|.github/workflows/ci.yml|\
        .github/workflows/generated-evidence.yml|.github/workflows/testflight.yml|\
        LastDBCloud.xcodeproj/project.pbxproj|\
        LastDBCloud.xcodeproj/xcshareddata/xcschemes/LastDBCloud.xcscheme|\
        LastDBCloud/Assets.xcassets/Contents.json|\
        LastDBCloud/Assets.xcassets/AppIcon.appiconset/Contents.json|\
        LastDBCloud/PrivacyInfo.xcprivacy)
          ;;
        *)
          unapproved_storekit_resources+=("$file")
          ;;
      esac
      ;;
  esac
done

project_file=LastDBCloud.xcodeproj/project.pbxproj
expected_project_object_ids="$(cat <<'OBJECTS'
A10000000000000000000001
A10000000000000000000002
A10000000000000000000003
A10000000000000000000004
A10000000000000000000005
A10000000000000000000006
A10000000000000000000007
A10000000000000000000008
A10000000000000000000009
A1000000000000000000000A
A1000000000000000000000B
A1000000000000000000000C
A1000000000000000000000D
A1000000000000000000000E
A1000000000000000000000F
OBJECTS
)"
actual_project_object_ids="$(
  sed -nE 's/^[[:space:]]*([A-F0-9]{24}) = \{.*/\1/p' "$project_file" | sort
)"
expected_project_isa_inventory="$(cat <<'ISAS'
PBXFileReference
PBXFileSystemSynchronizedRootGroup
PBXFrameworksBuildPhase
PBXGroup
PBXGroup
PBXNativeTarget
PBXProject
PBXResourcesBuildPhase
PBXSourcesBuildPhase
XCBuildConfiguration
XCBuildConfiguration
XCBuildConfiguration
XCBuildConfiguration
XCConfigurationList
XCConfigurationList
ISAS
)"
actual_project_isa_inventory="$(
  grep -Eo -- 'isa = [A-Za-z]+;' "$project_file" |
    sed -E 's/isa = ([A-Za-z]+);/\1/' | sort
)"
expected_build_settings="$(cat <<'SETTINGS'
ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS = YES;
CODE_SIGN_STYLE = Automatic;
CODE_SIGN_STYLE = Automatic;
CURRENT_PROJECT_VERSION = 1;
CURRENT_PROJECT_VERSION = 1;
DEVELOPMENT_TEAM = "";
DEVELOPMENT_TEAM = "";
GENERATE_INFOPLIST_FILE = YES;
GENERATE_INFOPLIST_FILE = YES;
INFOPLIST_KEY_CFBundleDisplayName = "LastDB";
INFOPLIST_KEY_CFBundleDisplayName = "LastDB";
INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO;
INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO;
INFOPLIST_KEY_LSApplicationCategoryType = "public.app-category.utilities";
INFOPLIST_KEY_LSApplicationCategoryType = "public.app-category.utilities";
INFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES;
INFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES;
INFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents = YES;
INFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents = YES;
INFOPLIST_KEY_UILaunchScreen_Generation = YES;
INFOPLIST_KEY_UILaunchScreen_Generation = YES;
INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone = "UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight";
IPHONEOS_DEPLOYMENT_TARGET = 17.0;
IPHONEOS_DEPLOYMENT_TARGET = 17.0;
MARKETING_VERSION = 0.1.0;
MARKETING_VERSION = 0.1.0;
PRODUCT_BUNDLE_IDENTIFIER = com.edgevector.lastdbcloud;
PRODUCT_BUNDLE_IDENTIFIER = com.edgevector.lastdbcloud;
PRODUCT_NAME = "$(TARGET_NAME)";
PRODUCT_NAME = "$(TARGET_NAME)";
SDKROOT = iphoneos;
SDKROOT = iphoneos;
SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;
SWIFT_COMPILATION_MODE = wholemodule;
SWIFT_EMIT_LOC_STRINGS = YES;
SWIFT_VERSION = 5.0;
SWIFT_VERSION = 5.0;
TARGETED_DEVICE_FAMILY = 1;
TARGETED_DEVICE_FAMILY = 1;
VALIDATE_PRODUCT = YES;
SETTINGS
)"
actual_build_settings="$(
  sed -n '/buildSettings = {/,/};/p' "$project_file" |
    sed -nE 's/^[[:space:]]*([^{}]+ = [^{}]+;)$/\1/p' | sort
)"
if [[ "$actual_project_object_ids" != "$expected_project_object_ids" ]] ||
   [[ "$actual_project_isa_inventory" != "$expected_project_isa_inventory" ]] ||
   [[ "$actual_build_settings" != "$expected_build_settings" ]] ||
   [[ "$(shasum -a 256 "$project_file" | awk '{print $1}')" != "d97826ba8c6cdbfa1b453951ac9e587ba3d5d87e1d3186f57b753fbf51351d14" ]] ||
   [[ "$(grep -Fc -- 'targets = (A10000000000000000000005);' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'buildPhases = (A10000000000000000000009, A1000000000000000000000A, A1000000000000000000000B);' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'fileSystemSynchronizedGroups = (A10000000000000000000006);' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'A1000000000000000000000C = { isa = XCBuildConfiguration; buildSettings = { CLANG_ENABLE_MODULES = YES; SWIFT_VERSION = 5.0; }; name = Debug; };' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'A1000000000000000000000D = { isa = XCBuildConfiguration; buildSettings = { CLANG_ENABLE_MODULES = YES; SWIFT_VERSION = 5.0; }; name = Release; };' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'A10000000000000000000002 = { isa = XCConfigurationList; buildConfigurations = (A1000000000000000000000C, A1000000000000000000000D); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'A10000000000000000000008 = { isa = XCConfigurationList; buildConfigurations = (A1000000000000000000000E, A1000000000000000000000F); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'buildConfigurationList = A10000000000000000000002;' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'buildConfigurationList = A10000000000000000000008;' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'mainGroup = A10000000000000000000003;' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'productRefGroup = A10000000000000000000004;' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'productReference = A10000000000000000000007;' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'isa = PBXFileSystemSynchronizedRootGroup; path = LastDBCloud; sourceTree = "<group>";' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = LastDBCloud.app; sourceTree = BUILT_PRODUCTS_DIR;' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;' "$project_file")" != "1" ]] ||
   [[ "$(grep -Fc -- 'rootObject = A10000000000000000000001;' "$project_file")" != "1" ]]; then
  unapproved_storekit_resources+=("LastDBCloud.xcodeproj/project.pbxproj")
fi
if [[ "${#unapproved_storekit_resources[@]}" != "0" ]]; then
  printf '%s:1: unapproved StoreKit resource/configuration boundary\n' \
    "${unapproved_storekit_resources[@]}"
  echo "Synchronized resources and configuration must not feed StoreKit product configuration." >&2
  exit 1
fi

production_root_compact="$(LC_ALL=C tr -d '[:space:]' < LastDBCloud/LastDBCloudApp.swift)"
if [[ "$(grep -Fo -- 'commerce:.unconfigured()' <<<"$production_root_compact" | wc -l | tr -d ' ')" != "1" ]] ||
   [[ "$production_root_compact" == *'.configured('* ]] ||
   [[ "$production_root_compact" == *'StoreKitProductConfiguration'* ]] ||
   [[ "$production_root_compact" == *'StoreKitCommerceClient('* ]]; then
  echo "The production root must wire only StoreKitCommerceClient.unconfigured()." >&2
  exit 1
fi

if grep -En -- '(https://|"Authorization"|URLSession|print\(|os_log|Logger\.)' \
     LastDBCloud/StoreKitCommerceClient.swift; then
  echo "StoreKit must remain isolated from endpoints, credentials, and sensitive logging." >&2
  exit 1
fi

if grep_files_report '(URLSession)' "${non_network_app_source_files[@]}" || \
  grep_files_report \
    '(downloadTask|dataTask|Process\(|NSTask|dlopen|lastdb-device-v1\.|DeviceCode\(|devices add|publisher_sig)' \
    "${app_source_files[@]}"; then
  echo "Only the Cloud account client may use URLSession; app source must not download, execute, or create a competing device or publisher flow." >&2
  exit 1
fi

expected_devices_policy="$(cat <<'POLICY'
    func support(for app: CompatibleApp) -> CompatibleAppSupport {
        if incompatibleAppIDs.contains(app.id) {
            return .incompatible
        }
        if app.id == "lastcorp" {
            return .managedViaDevices
        }
        if !app.nativeApps.isEmpty {
            return .nativeOnly
        }
        return .unknown
    }
POLICY
)"
actual_devices_policy="$(sed -n '/^    func support(for app: CompatibleApp) -> CompatibleAppSupport {$/,/^    }$/p' LastDBCloud/CompatibleAppCatalog.swift)"
if [[ "$actual_devices_policy" != "$expected_devices_policy" ]] ||
   grep -Eq -- '(^|[^[:alnum:]_])managedAppIDs([^[:alnum:]_]|$)' LastDBCloud/CompatibleAppCatalog.swift; then
  echo "Only LastCorp may use the Devices managed-enable path, after incompatible precedence." >&2
  exit 1
fi

if [[ "$(grep -Ec -- 'guard catalogIsFresh\(snapshot\) else' LastDBCloud/CompatibleAppsView.swift)" != "2" ]] ||
   ! grep -Eq -- '\.task\(id: catalogExpiry\)' LastDBCloud/CompatibleAppsView.swift ||
   ! grep -Eq -- '\.onChange\(of: scenePhase\)' LastDBCloud/CompatibleAppsView.swift ||
   ! grep -Eq -- 'if catalogIsFresh\(snapshot, at: catalogEvaluatedAt\)' LastDBCloud/CompatibleAppsView.swift; then
  echo "Verified catalog actions must expire while open, on foreground, and again at callback time." >&2
  exit 1
fi

if grep_repo_report '(XCTest|swift test|xcodebuild test|test-without-building)'; then
  echo "Test source or commands are retired for this repository." >&2
  exit 1
fi

git diff --check
