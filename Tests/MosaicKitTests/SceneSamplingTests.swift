import Testing
@testable import MosaicKit

struct SceneSamplingTests {
    private let scenes = [
        SceneSampling.Scene(start: 0, duration: 60),
        SceneSampling.Scene(start: 61, duration: 180),
        SceneSampling.Scene(start: 241, duration: 2),
    ]

    @Test func countFollowsDensityRate() {
        let tenMinutes = [SceneSampling.Scene(start: 0, duration: 600)]
        #expect(SceneSampling.count(for: tenMinutes, density: .xxl) == 5)
        #expect(SceneSampling.count(for: tenMinutes, density: .xxs) == 40)
    }

    @Test func samplesStayInsideTheirScenes() {
        for count in [1, 4, 17] {
            let samples = SceneSampling.samples(count, in: scenes)
            #expect(samples.count == count)
            #expect(samples.map(\.time) == samples.map(\.time).sorted())
            #expect(samples.allSatisfy { $0.time > $0.scene.start && $0.time < $0.scene.start + $0.scene.duration })
        }
    }
}
