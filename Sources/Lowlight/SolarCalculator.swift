import Foundation
import CoreLocation

enum SolarCondition: Equatable {
    case normal(sunrise: Date, sunset: Date)
    case polarDay
    case polarNight
}

struct SolarCalculator {
    private static func deg2rad(_ deg: Double) -> Double { deg * .pi / 180.0 }
    private static func rad2deg(_ rad: Double) -> Double { rad * 180.0 / .pi }

    static func solarTimes(
        for date: Date = Date(),
        coordinate: CLLocationCoordinate2D,
        timeZone: TimeZone = .current
    ) -> SolarCondition {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone

        let dayOfYear = cal.ordinality(of: .day, in: .year, for: date) ?? 1
        let lat = coordinate.latitude
        let lng = coordinate.longitude
        let lngHour = lng / 15.0

        func computeTime(isSunrise: Bool) -> (ut: Double?, condition: SolarCondition?) {
            let t = Double(dayOfYear) + ((isSunrise ? 6.0 : 18.0) - lngHour) / 24.0
            let mDeg = (0.9856 * t) - 3.289
            let mRad = deg2rad(mDeg)

            var lDeg = mDeg + (1.916 * sin(mRad)) + (0.020 * sin(2.0 * mRad)) + 282.634
            lDeg = lDeg.truncatingRemainder(dividingBy: 360.0)
            if lDeg < 0 { lDeg += 360.0 }
            let lRad = deg2rad(lDeg)

            var raDeg = rad2deg(atan(0.91764 * tan(lRad)))
            raDeg = raDeg.truncatingRemainder(dividingBy: 360.0)
            if raDeg < 0 { raDeg += 360.0 }

            let lQuadrant = floor(lDeg / 90.0) * 90.0
            let raQuadrant = floor(raDeg / 90.0) * 90.0
            raDeg += (lQuadrant - raQuadrant)
            let raHours = raDeg / 15.0

            let sinDec = 0.39782 * sin(lRad)
            let cosDec = cos(asin(sinDec))

            let zenithRad = deg2rad(90.8333) // Standard official zenith (90° 50')
            let latRad = deg2rad(lat)

            let cosH = (cos(zenithRad) - (sinDec * sin(latRad))) / (cosDec * cos(latRad))

            if cosH > 1.0 {
                return (nil, .polarNight)
            }
            if cosH < -1.0 {
                return (nil, .polarDay)
            }

            let hDeg = isSunrise ? (360.0 - rad2deg(acos(cosH))) : rad2deg(acos(cosH))
            let hHours = hDeg / 15.0

            let tLocal = hHours + raHours - (0.06571 * t) - 6.622
            var ut = tLocal - lngHour
            ut = ut.truncatingRemainder(dividingBy: 24.0)
            if ut < 0 { ut += 24.0 }

            return (ut, nil)
        }

        let riseRes = computeTime(isSunrise: true)
        if let cond = riseRes.condition { return cond }

        let setRes = computeTime(isSunrise: false)
        if let cond = setRes.condition { return cond }

        guard let riseUT = riseRes.ut, let setUT = setRes.ut else {
            return .polarDay
        }

        let startOfDay = cal.startOfDay(for: date)
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let utcComponents = cal.dateComponents([.year, .month, .day], from: startOfDay)
        guard let utcDayStart = utcCal.date(from: utcComponents) else {
            return .polarDay
        }

        func makeLocalDate(utHours: Double) -> Date {
            var d = utcDayStart.addingTimeInterval(utHours * 3600.0)
            let comp = cal.dateComponents([.day], from: d)
            let targetComp = cal.dateComponents([.day], from: date)
            if let targetDay = targetComp.day, let dDay = comp.day {
                if dDay < targetDay {
                    d = d.addingTimeInterval(86400.0)
                } else if dDay > targetDay {
                    d = d.addingTimeInterval(-86400.0)
                }
            }
            return d
        }

        let sunriseDate = makeLocalDate(utHours: riseUT)
        let sunsetDate = makeLocalDate(utHours: setUT)

        return .normal(sunrise: sunriseDate, sunset: sunsetDate)
    }

    /// Determines whether the given date is in night time (between sunset and sunrise).
    static func isNight(
        at date: Date = Date(),
        coordinate: CLLocationCoordinate2D,
        timeZone: TimeZone = .current
    ) -> Bool {
        let condition = solarTimes(for: date, coordinate: coordinate, timeZone: timeZone)
        switch condition {
        case .polarDay:
            return false
        case .polarNight:
            return true
        case .normal(let sunrise, let sunset):
            if date < sunrise {
                return true
            } else if date < sunset {
                return false
            } else {
                return true
            }
        }
    }

    /// Computes the next boundary date (either next sunrise or next sunset) from `date`.
    static func nextBoundary(
        from date: Date = Date(),
        coordinate: CLLocationCoordinate2D,
        timeZone: TimeZone = .current
    ) -> Date {
        let todayCondition = solarTimes(for: date, coordinate: coordinate, timeZone: timeZone)
        switch todayCondition {
        case .polarDay, .polarNight:
            // Re-evaluate tomorrow
            return date.addingTimeInterval(86400.0)
        case .normal(let sunrise, let sunset):
            if date < sunrise {
                return sunrise
            } else if date < sunset {
                return sunset
            } else {
                // Next event is tomorrow's sunrise
                let tomorrow = date.addingTimeInterval(86400.0)
                let tomorrowCond = solarTimes(for: tomorrow, coordinate: coordinate, timeZone: timeZone)
                if case .normal(let tomorrowSunrise, _) = tomorrowCond {
                    return tomorrowSunrise
                }
                return tomorrow
            }
        }
    }
}
