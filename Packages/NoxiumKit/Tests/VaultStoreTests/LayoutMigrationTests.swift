import Foundation
import Testing
@testable import VaultStore

/// The library moved from film strips to day cards. Vaults saved on film strips before that
/// move once; a choice made afterwards is kept.
@Suite("Library layout migration")
struct LayoutMigrationTests {
    func decode(_ json: String) throws -> VaultMeta {
        try JSONDecoder().decode(VaultMeta.self, from: Data(json.utf8))
    }

    @Test func oldFilmStripVaultMovesToDayCards() throws {
        let meta = try decode(#"{"name":"Main","layout":"filmStrip"}"#)
        #expect(meta.layout == .grid)
        #expect(meta.layoutVersion == 2)
    }

    @Test func oldListVaultKeepsList() throws {
        #expect(try decode(#"{"name":"Main","layout":"list"}"#).layout == .list)
    }

    @Test func filmStripsChosenAfterTheMoveAreKept() throws {
        var meta = VaultMeta(name: "Main", role: .main)
        meta.layout = .filmStrip
        let saved = try JSONEncoder().encode(meta)
        #expect(try JSONDecoder().decode(VaultMeta.self, from: saved).layout == .filmStrip)
    }

    @Test func newVaultsStartOnDayCards() {
        #expect(VaultMeta(name: "Main", role: .main).layout == .grid)
    }
}
