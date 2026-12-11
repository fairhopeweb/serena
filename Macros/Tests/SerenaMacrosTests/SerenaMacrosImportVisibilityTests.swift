public import SerenaMacros
import Testing

extension EnvironmentValues {
  @Entry var importOnlyEnvFlag: Bool = true
  @Entry var importOnlyOptionalTag: String?
  @SerenaMacros.Entry var importOnlyQualifiedAttr: String = "qualified"
  @Entry public var macroPublicTier: Int = 1
  @Entry public private(set) var macroReadOnlyTier: Int = 10

  mutating func updateMacroReadOnlyTier(_ value: Int) {
    macroReadOnlyTier = value
  }
}

extension SerenaMacros.EnvironmentValues {
  @Entry var serenaMacrosQualifiedEnv: String = "from-macros-module"
}

extension AppStorageValues {
  @Entry("importOnly.flag") var importOnlyStorageFlag: Bool = false
  @Entry var importOnlyDefaultKey: Int = 42
  @Entry("prefs.publicFlag") public var macroPublicFlag: Bool = false
}

extension SerenaMacros.AppStorageValues {
  @Entry("macros.qualified.key") var serenaMacrosQualifiedStorage: Int = 7
}

@Suite("SerenaMacros Import-Only Visibility")
struct SerenaMacrosImportVisibilityTests {
  @Test("@Entry compiles cleanly when importing only SerenaMacros without SerenaUI")
  func importOnlySerenaMacrosCompiles() {
    var env = EnvironmentValues()
    #expect(env.importOnlyEnvFlag == true)
    #expect(env.importOnlyOptionalTag == nil)
    #expect(env.importOnlyQualifiedAttr == "qualified")
    #expect(env.macroPublicTier == 1)
    #expect(env.macroReadOnlyTier == 10)
    #expect(env.serenaMacrosQualifiedEnv == "from-macros-module")

    env.importOnlyEnvFlag = false
    env.importOnlyOptionalTag = "set"
    env.macroPublicTier = 3
    env.updateMacroReadOnlyTier(20)
    #expect(env.importOnlyEnvFlag == false)
    #expect(env.importOnlyOptionalTag == "set")
    #expect(env.macroPublicTier == 3)
    #expect(env.macroReadOnlyTier == 20)

    let store = MemoryAppStorageProvider()
    let customStorage = AppStorage(\.importOnlyStorageFlag, store: store)
    #expect(customStorage.key == "importOnly.flag")
    #expect(customStorage.defaultValue == false)

    let defaultStorage = AppStorage(\.importOnlyDefaultKey, store: store)
    #expect(defaultStorage.key == "importOnlyDefaultKey")
    #expect(defaultStorage.defaultValue == 42)

    let publicStorage = AppStorage(\.macroPublicFlag, store: store)
    #expect(publicStorage.key == "prefs.publicFlag")
    #expect(publicStorage.defaultValue == false)

    let qualifiedStorage = AppStorage(\.serenaMacrosQualifiedStorage, store: store)
    #expect(qualifiedStorage.key == "macros.qualified.key")
    #expect(qualifiedStorage.defaultValue == 7)
  }
}
