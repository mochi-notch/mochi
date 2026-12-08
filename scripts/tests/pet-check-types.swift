// Lightweight host types for standalone importer checks without Xcode.
// The app build and XCTest suite cover the real MochiState and renderer integration.
import AppKit
enum MochiTask { case idle, working, waiting, sleeping, waving, compacting }
enum MochiSpriteFamily: String { case codex, terminal, claude, gemini }
enum CodexMascot { case rocky, terminal }
enum AgentProvider: CaseIterable { case codex, claude, gemini }
struct MochiState: Equatable { var task: MochiTask; var spriteFamily: MochiSpriteFamily }
