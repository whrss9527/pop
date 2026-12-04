import XCTest
@testable import Pop

final class InterfaceAppearanceTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "InterfaceAppearanceTests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testDefaultsToFollowSystem() {
        XCTAssertEqual(InterfaceAppearance.stored(in: defaults), .system)
        XCTAssertNil(InterfaceAppearance.system.appearance)
    }

    func testStoresChoiceAndClearsItForSystem() {
        InterfaceAppearance.store(.dark, in: defaults)
        XCTAssertEqual(InterfaceAppearance.stored(in: defaults), .dark)
        XCTAssertEqual(InterfaceAppearance.dark.appearance?.name, .darkAqua)
        InterfaceAppearance.store(.system, in: defaults)
        XCTAssertNil(defaults.object(forKey: InterfaceAppearance.defaultsKey))
    }
}
