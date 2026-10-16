import Testing
import Foundation
import CoreLocation
@testable import Lowlight

struct SolarCalculatorTests {
    private static let isoFormatter: DateFormatter = {
        let df = DateFormatter()
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df
    }()

    private func assertSolarTimes(
        coordinate: CLLocationCoordinate2D,
        timeZone: TimeZone,
        year: Int,
        month: Int,
        day: Int,
        expectedSunriseUTC: String,
        expectedSunsetUTC: String
    ) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard let date = cal.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              let expectedSunrise = Self.isoFormatter.date(from: expectedSunriseUTC),
              let expectedSunset = Self.isoFormatter.date(from: expectedSunsetUTC) else {
            #expect(Bool(false), "Invalid test dates")
            return
        }

        let result = SolarCalculator.solarTimes(for: date, coordinate: coordinate, timeZone: timeZone)
        guard case .normal(let sunrise, let sunset) = result else {
            #expect(Bool(false), "Expected normal sunrise and sunset")
            return
        }

        let riseDiff = abs(sunrise.timeIntervalSince(expectedSunrise))
        let setDiff = abs(sunset.timeIntervalSince(expectedSunset))

        #expect(riseDiff <= 60.0, "Sunrise should match NOAA reference within 1 minute")
        #expect(setDiff <= 60.0, "Sunset should match NOAA reference within 1 minute")
    }

    @Test func aradRomaniaNOAAReference() {
        let arad = CLLocationCoordinate2D(latitude: 46.1866, longitude: 21.3123)
        let tz = TimeZone(identifier: "Europe/Bucharest")!

        // Autumn (Today)
        assertSolarTimes(coordinate: arad, timeZone: tz, year: 2026, month: 10, day: 16,
                         expectedSunriseUTC: "2026-10-16 04:52:55", expectedSunsetUTC: "2026-10-16 15:46:57")
        // Summer Solstice
        assertSolarTimes(coordinate: arad, timeZone: tz, year: 2026, month: 6, day: 21,
                         expectedSunriseUTC: "2026-06-21 02:43:07", expectedSunsetUTC: "2026-06-21 18:30:00")
        // Winter Solstice
        assertSolarTimes(coordinate: arad, timeZone: tz, year: 2026, month: 12, day: 21,
                         expectedSunriseUTC: "2026-12-21 06:14:18", expectedSunsetUTC: "2026-12-21 14:51:16")
    }

    @Test func leedsYorkshireNOAAReference() {
        let leeds = CLLocationCoordinate2D(latitude: 53.8008, longitude: -1.5491)
        let tz = TimeZone(identifier: "Europe/London")!

        // Autumn (Today)
        assertSolarTimes(coordinate: leeds, timeZone: tz, year: 2026, month: 10, day: 16,
                         expectedSunriseUTC: "2026-10-16 06:35:25", expectedSunsetUTC: "2026-10-16 17:07:07")
        // Summer Solstice
        assertSolarTimes(coordinate: leeds, timeZone: tz, year: 2026, month: 6, day: 21,
                         expectedSunriseUTC: "2026-06-21 03:34:55", expectedSunsetUTC: "2026-06-21 20:41:07")
        // Winter Solstice
        assertSolarTimes(coordinate: leeds, timeZone: tz, year: 2026, month: 12, day: 21,
                         expectedSunriseUTC: "2026-12-21 08:21:56", expectedSunsetUTC: "2026-12-21 15:46:35")
    }

    @Test func cupertinoCaliforniaNOAAReference() {
        let cupertino = CLLocationCoordinate2D(latitude: 37.3382, longitude: -121.8863)
        let tz = TimeZone(identifier: "America/Los_Angeles")!

        // Autumn (Today)
        assertSolarTimes(coordinate: cupertino, timeZone: tz, year: 2026, month: 10, day: 16,
                         expectedSunriseUTC: "2026-10-16 14:16:38", expectedSunsetUTC: "2026-10-17 01:28:50")
        // Summer Solstice
        assertSolarTimes(coordinate: cupertino, timeZone: tz, year: 2026, month: 6, day: 21,
                         expectedSunriseUTC: "2026-06-21 12:47:16", expectedSunsetUTC: "2026-06-22 03:31:36")
        // Winter Solstice
        assertSolarTimes(coordinate: cupertino, timeZone: tz, year: 2026, month: 12, day: 21,
                         expectedSunriseUTC: "2026-12-21 15:18:06", expectedSunsetUTC: "2026-12-22 00:53:27")
    }

    @Test func polarDayAndNight() {
        let tromso = CLLocationCoordinate2D(latitude: 69.6492, longitude: 18.9553)
        let oslo = TimeZone(identifier: "Europe/Oslo")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = oslo

        let summerDate = cal.date(from: DateComponents(year: 2026, month: 6, day: 21, hour: 12))!
        let summerResult = SolarCalculator.solarTimes(for: summerDate, coordinate: tromso, timeZone: oslo)
        #expect(summerResult == .polarDay)

        let winterDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))!
        let winterResult = SolarCalculator.solarTimes(for: winterDate, coordinate: tromso, timeZone: oslo)
        #expect(winterResult == .polarNight)
    }
}
