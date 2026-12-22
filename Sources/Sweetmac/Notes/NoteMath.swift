import Foundation

/// Evaluates each line independently, carrying successful definitions forward within a note.
struct NoteMath {
  static func results(for text: String, rates: [String: Double]) -> [String?] {
    var units = standardUnits
    for (code, rate) in rates where rate.isFinite && rate > 0 {
      units[code.lowercased()] = Unit(name: code, family: "currency", scale: 1 / rate)
    }
    units["usd"] = Unit(name: "USD", family: "currency", scale: 1)
    for (alias, code) in currencies { units[alias] = units[code] }

    let context = Context()
    var fence: String?
    return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { raw in
      guard raw.utf8.count <= 4096 else { return nil }
      var line = raw.trimmingCharacters(in: .whitespaces).lowercased()
      if line.hasPrefix("```") || line.hasPrefix("~~~") {
        let marker = String(line.prefix(3))
        if fence == nil { fence = marker } else if fence == marker { fence = nil }
        return nil
      }
      guard fence == nil else { return nil }
      if line.isEmpty || line.hasPrefix("#") {
        context.closeSection()
        return nil
      }
      if let comment = line.range(of: "//") { line = String(line[..<comment.lowerBound]) }
      for marker in ["- [ ] ", "- [x] ", "- ", "* ", "+ ", "> ", "• "] where line.hasPrefix(marker)
      {
        line.removeFirst(marker.count)
      }
      line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "_", with: " ")
      let matches = token.matches(in: line, range: NSRange(line.startIndex..., in: line))
      guard matches.count <= 256 else { return nil }
      let source = line as NSString
      var words = matches.map { source.substring(with: $0.range) }
      if words.last == "?" { words.removeLast() }
      // Keep common date forms out of arithmetic and running totals.
      if words.count == 5,
        date.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
      {
        return nil
      }
      if words.starts(with: ["what", "is"]) { words.removeFirst(2) }
      if words.first == "calculate" { words.removeFirst() }

      let explicit = words.last == "="
      if explicit { words.removeLast() }
      var definition: String?
      if let split = words.firstIndex(where: { ["=", ":", "equals", "is"].contains($0) }) {
        let left = words[..<split]
        let right = words[(split + 1)...]
        if right.isEmpty { return nil }
        if isName(left) {
          definition = left.joined(separator: " ")
          words = Array(right)
        } else if isName(right) {
          definition = right.joined(separator: " ")
          words = Array(left)
        } else {
          return nil
        }
      }
      guard !words.isEmpty else { return nil }
      var parser = Parser(words: words, context: context, units: units)
      guard let result = parser.evaluate() else { return nil }
      if let definition { context.variables[definition] = result }
      context.previous = result
      if !parser.usedSubtotal { context.section.append(result) }
      return explicit || parser.didCalculate ? result.formatted : nil
    }
  }

  private static func isName(_ words: ArraySlice<String>) -> Bool {
    (1...8).contains(words.count) && words.allSatisfy { $0.first?.isLetter == true }
  }

  private static let date = try! NSRegularExpression(
    pattern: #"^(?:(?:19|20)\d{2}[-/]\d{1,2}[-/]\d{1,2}|\d{1,2}[-/]\d{1,2}[-/](?:19|20)\d{2})$"#)

  private static let token = try! NSRegularExpression(
    pattern:
      #"(?:(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?|\.[0-9]+)(?:e[+-]?[0-9]+)?|\p{L}[\p{L}_]*|->|\S"#
  )

  private struct Unit {
    let name: String
    let family: String
    let scale: Double
    var offset: Double = 0
  }

  private static let currencies = [
    "$": "usd", "dollar": "usd", "dollars": "usd", "€": "eur", "euro": "eur", "euros": "eur",
    "ur": "eur", "£": "gbp", "₹": "inr", "rupee": "inr", "rupees": "inr", "¥": "jpy",
  ]

  private static let standardUnits: [String: Unit] = {
    var units: [String: Unit] = [:]
    func add(_ aliases: String, _ family: String, _ scale: Double, offset: Double = 0) {
      let names = aliases.components(separatedBy: " ")
      let unit = Unit(name: names[0], family: family, scale: scale, offset: offset)
      for name in names { units[name.lowercased()] = unit }
    }
    add("mm millimeter millimeters millimetre millimetres", "length", 0.001)
    add("cm centimeter centimeters centimetre centimetres", "length", 0.01)
    add("m meter meters metre metres", "length", 1)
    add("km kilometer kilometers kilometre kilometres", "length", 1000)
    add("in inch inches", "length", 0.0254)
    add("ft foot feet", "length", 0.3048)
    add("yd yard yards", "length", 0.9144)
    add("mi mile miles", "length", 1609.344)
    add("mg milligram milligrams", "mass", 0.001)
    add("g gram grams", "mass", 1)
    add("kg kilogram kilograms kilo kilos", "mass", 1000)
    add("lb lbs pound pounds", "mass", 453.59237)
    add("oz ounce ounces", "mass", 28.349523125)
    add("ms millisecond milliseconds", "time", 0.001)
    add("s sec secs second seconds", "time", 1)
    add("min mins minute minutes", "time", 60)
    add("h hr hrs hour hours", "time", 3600)
    add("d day days", "time", 86400)
    add("wk week weeks", "time", 604800)
    add("mL milliliter milliliters millilitre millilitres", "volume", 0.001)
    add("L liter liters litre litres", "volume", 1)
    add("gal gallon gallons", "volume", 3.785411784)
    add("KB kilobyte kilobytes", "data", 1e3)
    add("MB megabyte megabytes", "data", 1e6)
    add("GB gigabyte gigabytes", "data", 1e9)
    add("TB terabyte terabytes", "data", 1e12)
    add("°C c celsius", "temperature", 1)
    add("°F f fahrenheit", "temperature", 5 / 9, offset: -160 / 9)
    return units
  }()

  private struct Value {
    var number: Double
    var unit: Unit?
    var percent = false

    func converted(to target: Unit) -> Double? {
      guard let unit, unit.family == target.family else { return nil }
      return (number * unit.scale + unit.offset - target.offset) / target.scale
    }

    var formatted: String {
      let value = percent ? number * 100 : number
      let digits: String
      if abs(value) >= 1e15 || (value != 0 && abs(value) < 1e-8) {
        digits = String(format: "%.8g", value)
      } else {
        digits = (value == 0 ? 0 : value).formatted(
          .number.locale(Locale(identifier: "en_US")).precision(.fractionLength(0...8)))
      }
      return digits + (unit.map { " " + $0.name } ?? (percent ? "%" : ""))
    }

    func applying(_ op: String, _ rhs: Value) -> Value? {
      switch op {
      case "+", "-":
        let sign = op == "+" ? 1.0 : -1.0
        if rhs.percent && !percent {
          return Value(number: number * (1 + sign * rhs.number), unit: unit)
        }
        if let target = rhs.unit, let lhs = converted(to: target) {
          return Value(number: lhs + sign * rhs.number, unit: target)
        }
        guard unit == nil, rhs.unit == nil else { return nil }
        return Value(number: number + sign * rhs.number, percent: percent && rhs.percent)
      case "on", "off":
        guard percent else { return nil }
        return rhs.applying(op == "on" ? "+" : "-", self)
      case "*":
        guard unit == nil || rhs.unit == nil else { return nil }
        return Value(number: number * rhs.number, unit: unit ?? rhs.unit)
      case "/":
        guard rhs.number != 0 else { return nil }
        if let target = rhs.unit {
          guard let lhs = converted(to: target) else { return nil }
          return Value(number: lhs / rhs.number)
        }
        return Value(number: number / rhs.number, unit: unit)
      case "mod":
        guard unit == nil, rhs.unit == nil, rhs.number != 0 else { return nil }
        return Value(number: number.truncatingRemainder(dividingBy: rhs.number))
      case "^":
        guard unit == nil, rhs.unit == nil else { return nil }
        return Value(number: pow(number, rhs.number))
      default: return nil
      }
    }
  }

  private struct Total {
    var value: Value?
    var count = 0

    mutating func append(_ item: Value) {
      guard !item.percent else { return }
      value = count == 0 ? item : value?.applying("+", item)
      count += 1
    }

    var average: Value? { value?.applying("/", Value(number: Double(count))) }
  }

  private final class Context {
    var variables: [String: Value] = [:]
    var previous: Value?
    var section = Total()
    var closed = Total()

    func closeSection() {
      if let value = section.value { closed.append(value) }
      section = Total()
    }
  }

  private struct Parser {
    let words: [String]
    let context: Context
    let units: [String: Unit]
    var index = 0
    var didCalculate = false
    var usedSubtotal = false
    var depth = 0

    private static let operators = [
      "+": "+", "plus": "+", "add": "+", "-": "-", "−": "-", "minus": "-", "less": "-",
      "*": "*", "×": "*", "x": "*", "times": "*", "of": "*", "on": "on", "off": "off",
      "multiplied": "*",
      "/": "/", "÷": "/", "divided": "/", "over": "/", "^": "^", "mod": "mod",
    ]
    private static let scales: [String: Double] = [
      "k": 1e3, "thousand": 1e3, "mil": 1e6, "million": 1e6, "mn": 1e6,
      "b": 1e9, "bn": 1e9, "billion": 1e9, "lakh": 1e5, "crore": 1e7,
    ]
    private static let small = [
      "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
      "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
      "nineteen",
    ]
    private static let tens = [
      "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70,
      "eighty": 80, "ninety": 90,
    ]

    private var current: String { index < words.count ? words[index] : "" }

    @discardableResult
    private mutating func eat(_ options: String...) -> Bool {
      guard options.contains(current) else { return false }
      index += 1
      return true
    }

    mutating func evaluate() -> Value? {
      guard var value = expression() else { return nil }
      if current == "as",
        words[(index + 1)...].first.map({ ["a", "%", "percent"].contains($0) }) == true
      {
        index += 1
        eat("a")
        guard eat("%", "percent"), eat("of"), let base = expression(),
          let ratio = value.applying("/", base), ratio.unit == nil,
          (ratio.number * 100).isFinite
        else { return nil }
        value = Value(number: ratio.number, percent: true)
        didCalculate = true
      } else if eat("to", "in", "as", "->", "→") {
        eat("°")
        guard let target = units[current], let amount = value.converted(to: target) else {
          return nil
        }
        index += 1
        value = Value(number: amount, unit: target)
        didCalculate = true
      }
      guard index == words.count, value.number.isFinite else { return nil }
      return value
    }

    private mutating func expression(_ minimum: Int = 0) -> Value? {
      guard depth < 48 else { return nil }
      depth += 1
      defer { depth -= 1 }
      var lhs: Value
      if eat("-", "−", "minus", "negative") {
        guard let value = expression(3) else { return nil }
        lhs = value
        lhs.number.negate()
      } else {
        guard let value = primary() else { return nil }
        lhs = value
      }
      while let op = current == "(" ? "*" : Self.operators[current] {
        let precedence = op == "^" ? 3 : (["*", "/", "off", "on", "mod"].contains(op) ? 2 : 1)
        if precedence < minimum { break }
        let by = current == "multiplied" || current == "divided"
        if current != "(" { index += 1 }
        if by { eat("by") }
        guard let rhs = expression(precedence + (op == "^" ? 0 : 1)),
          let result = lhs.applying(op, rhs), result.number.isFinite
        else { return nil }
        lhs = result
        didCalculate = true
      }
      return lhs
    }

    private mutating func primary() -> Value? {
      var value: Value
      if eat("(") {
        guard let nested = expression(), eat(")") else { return nil }
        value = nested
      } else if eat("sqrt", "√") {
        guard let operand = expression(4), operand.unit == nil, operand.number >= 0 else {
          return nil
        }
        value = Value(number: sqrt(operand.number))
        didCalculate = true
      } else if eat("pi", "π") {
        value = Value(number: .pi)
        didCalculate = true
      } else if let reference = reference() {
        value = reference
        didCalculate = true
      } else {
        // Allow short labels before amounts, e.g. “revenue 10k minus expenses 3.5k”.
        let start = index
        while current.first?.isLetter == true, units[current] == nil,
          Self.operators[current] == nil, Self.tens[current] == nil, !Self.small.contains(current),
          index - start < 4
        {
          index += 1
        }
        let currency = units[current].flatMap { $0.family == "currency" ? $0 : nil }
        if currency != nil { index += 1 }
        guard let amount = number() else { return nil }
        value = Value(number: amount, unit: currency)
      }
      if eat("!") {
        let n = value.number
        guard value.unit == nil, n >= 0, n <= 170, n == n.rounded() else { return nil }
        value = Value(number: (1...max(1, Int(n))).reduce(1.0) { $0 * Double($1) })
        didCalculate = true
      }
      if eat("%", "percent") {
        guard value.unit == nil else { return nil }
        value.number /= 100
        value.percent = true
      } else if value.unit == nil, !value.percent {
        let degree = eat("°")
        if let unit = units[current],
          current != "in" || index + 1 == words.count || units[words[index + 1]] == nil
        {
          value.unit = unit
          index += 1
        }
        if degree && value.unit?.family != "temperature" { return nil }
      }
      return value.number.isFinite ? value : nil
    }

    private mutating func reference() -> Value? {
      guard current.first?.isLetter == true else { return nil }
      let variables = context.variables
      for end in stride(from: min(index + 8, words.count), through: index + 1, by: -1) {
        if let value = variables[words[index..<end].joined(separator: " ")] {
          index = end
          return value
        }
      }
      if eat("prev", "previous", "ans", "last") { return context.previous }
      if eat("sum", "total") {
        usedSubtotal = true
        return context.section.value
      }
      if eat("avg", "average", "mean") {
        usedSubtotal = true
        return context.section.average
      }
      if current == "grand", words.dropFirst(index + 1).first == "total" {
        index += 2
        usedSubtotal = true
        return context.closed.value
      }
      return nil
    }

    private mutating func number() -> Double? {
      var total = 0.0
      var previous = Double.infinity
      while true {
        guard var amount = numeral() else { return previous.isFinite ? total : nil }
        if eat("hundred") {
          amount *= 100
          if current == "and" { index += 1 }
          amount += numeral() ?? 0
        }
        guard let scale = Self.scales[current], scale < previous else { return total + amount }
        total += amount * scale
        previous = scale
        didCalculate = true
        index += 1
      }
    }

    private mutating func numeral() -> Double? {
      if current.first?.isNumber == true || current.first == ".",
        let number = Double(current.replacingOccurrences(of: ",", with: ""))
      {
        index += 1
        return number
      }
      if let n = Self.small.firstIndex(of: current) {
        index += 1
        return Double(n)
      }
      if let n = Self.tens[current] {
        index += 1
        if let ones = Self.small.firstIndex(of: current), ones < 10 {
          index += 1
          return Double(n + ones)
        }
        return Double(n)
      }
      return nil
    }
  }
}
