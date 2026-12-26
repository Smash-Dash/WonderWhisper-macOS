import Foundation
import Testing
@testable import WonderWhisper

/// Upgrading users keep their settings, privacy grants, Keychain items and files only while
/// these identifiers stay exactly as shipped. They are spelled out literally here on purpose:
/// a rename anywhere must fail this test, not follow the constant.
struct StorageIdentityPinTests {
  @Test func shippingIdentifiersAreTheHermesEraOnes() {
    #expect(AppConfig.bundleIdentifier == "com.danekapoor.hermeswhisper")
    #expect(AppConfig.appSupportDirectoryName == "HermesWhisper")
    #expect(AppConfig.originalBundleIdentifier == "com.slumdev88.wonderwhisper.WonderWhisper-Mac")
    #expect(AppConfig.originalAppSupportDirectoryName == "WonderWhisper")
  }

  /// The UserDefaults domain and the TCC grants follow the built app's bundle identifier.
  @Test func hostAppIsBuiltUnderTheShippingBundleIdentifier() throws {
    // When QA must run under a separate identity, pin both products. The host adds only the
    // QA prefix to the inherited identifier. Inspect the ordinary build without launching it.
    if let path = ProcessInfo.processInfo.environment["WW_TEST_SHIPPING_APP"] {
      #expect(Bundle.main.bundleIdentifier == "org.qa.com.danekapoor.hermeswhisper")
      let shipping = try #require(Bundle(path: path))
      let executable = try #require(shipping.executablePath)
      #expect(FileManager.default.isExecutableFile(atPath: executable))
      #expect(shipping.bundleIdentifier == "com.danekapoor.hermeswhisper")
    } else {
      #expect(Bundle.main.bundleIdentifier == "com.danekapoor.hermeswhisper")
    }
  }

  /// Outside tests and QA builds the Keychain service is the bundle identifier; under tests it
  /// is a separate name that never matches the shipping or legacy service.
  @Test func keychainServiceUnderTestsIsNeverAShippingOne() {
    #expect(KeychainService.testService == "com.danekapoor.hermeswhisper.tests")
    #expect(KeychainService.service == KeychainService.testService)
    #expect(KeychainService.service != "com.danekapoor.hermeswhisper")
    #expect(KeychainService.originalService != "com.slumdev88.wonderwhisper.WonderWhisper-Mac")
  }
}
