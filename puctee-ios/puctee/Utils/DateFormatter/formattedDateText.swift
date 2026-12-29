import Foundation

func formattedDateText(from date: Date, locale: Locale = .autoupdatingCurrent,
                       timeZone: TimeZone = .autoupdatingCurrent) -> String {
  date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened,
                                  locale: locale, timeZone: timeZone))
}
