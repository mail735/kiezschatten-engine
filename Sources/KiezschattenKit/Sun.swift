import Foundation

/// Sonnenstand nach der vereinfachten NOAA/Astronomical-Almanac-Formel (Port von sun.py).
/// Genauigkeit ca. 0,5 Grad – für Schattenrouting ausreichend.
public struct SunPosition: Sendable, Hashable {
    /// Azimut in Grad ab Nord im Uhrzeigersinn.
    public var azimuth: Double
    /// Höhe über dem Horizont in Grad.
    public var elevation: Double

    public init(azimuth: Double, elevation: Double) {
        self.azimuth = azimuth
        self.elevation = elevation
    }

    public var isUp: Bool { elevation > 0 }

    public static func at(_ date: Date, lat: Double, lon: Double) -> SunPosition {
        let rad = Double.pi / 180
        let jd = date.timeIntervalSince1970 / 86400.0 + 2440587.5
        let n = jd - 2451545.0
        let meanLon = mod(280.460 + 0.9856474 * n, 360)
        let g = mod(357.528 + 0.9856003 * n, 360) * rad
        let eclLon = (meanLon + 1.915 * sin(g) + 0.020 * sin(2 * g)) * rad
        let eps = (23.439 - 0.0000004 * n) * rad
        let ra = atan2(cos(eps) * sin(eclLon), cos(eclLon))
        let dec = asin(sin(eps) * sin(eclLon))
        let gmstH = mod(18.697374558 + 24.06570982441908 * n, 24)
        let lst = mod(gmstH * 15 + lon, 360) * rad
        let ha = lst - ra
        let phi = lat * rad
        let el = asin(sin(phi) * sin(dec) + cos(phi) * cos(dec) * cos(ha))
        let az = atan2(-sin(ha), tan(dec) * cos(phi) - sin(phi) * cos(ha))
        return SunPosition(azimuth: mod(az / rad, 360), elevation: el / rad)
    }

    /// Einheitsvektor zur Sonne in der Ebene (x = Ost, y = Nord).
    public var towardsSun: Vec2 {
        let a = azimuth * .pi / 180
        return Vec2(sin(a), cos(a))
    }

    /// Länge des Schattens eines Objekts der Höhe `height` (gedeckelt), nil bei Nacht.
    public func shadowLength(height: Double, maxLength: Double = 300) -> Double? {
        guard elevation > 0 else { return nil }
        return min(height / tan(elevation * .pi / 180), maxLength)
    }

    /// Versatz (dx, dy) in Metern, um den ein Punkt in Höhe `height` seinen Schatten wirft.
    /// Der Schatten fällt entgegen der Sonnenrichtung.
    public func shadowVector(height: Double, maxLength: Double = 300) -> Vec2? {
        guard let l = shadowLength(height: height, maxLength: maxLength) else { return nil }
        return towardsSun * (-l)
    }

    /// Python-`%`: Ergebnis hat das Vorzeichen des Divisors.
    @inline(__always) static func mod(_ a: Double, _ m: Double) -> Double {
        let r = a.truncatingRemainder(dividingBy: m)
        return r < 0 ? r + m : r
    }
}
