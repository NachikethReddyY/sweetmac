import XCTest

@testable import Sweetmac

final class NoteMathTests: XCTestCase {
  private func check(
    _ text: String, _ expected: [String?], file: StaticString = #filePath, line: UInt = #line
  ) {
    let rates = ["EUR": 0.9, "INR": 80.0, "GBP": 0.75]
    XCTAssertEqual(NoteMath.results(for: text, rates: rates), expected, file: file, line: line)
  }

  func testConversions() {
    check(
      "10 USD to EUR\n10 USD to UR\n$10 in rupees\nEUR 9 -> USD\n£15 to €",
      ["9 EUR", "9 EUR", "800 INR", "10 USD", "18 EUR"])
    check(
      "1m + 50 cm\n1.7834m + 873cm\n1 m + 2 ft to cm\n3 feet in inches",
      ["150 cm", "1,051.34 cm", "160.96 cm", "36 in"])
    check(
      "90 minutes in hours\n2 kg to g\n32°F to °C\n2 km / 500 m",
      ["1.5 h", "2,000 g", "0 °C", "4"])
  }

  func testProse() {
    check(
      "10k + 54k\n1 mil + 43k\none million plus 43 thousand\nwhat is five times twenty two?",
      ["64,000", "1,043,000", "1,043,000", "110"])
    check(
      "revenue 10k minus expenses 3.5k equals profit\nprofit divided by two",
      ["6,500", "3,250"])
    check(
      "monthly revenue = 10k\nexpenses = 3.5k\nprofit = monthly revenue - expenses\nProfit * 2",
      ["10,000", "3,500", "6,500", "13,000"])
    check("profit * 2", [nil])
  }

  func testPrecedenceAndPercent() {
    check("1,000 + 2 * 3\n(3 + 2) × 4\n2^3^2\n-2^2\n2 * -3", ["1,006", "20", "512", "-4", "-6"])
    check("20% of 450\n200 + 10%\n$200 - 15 percent\n10% * 100", ["90", "220", "170 USD", "10"])
  }

  func testNotes() {
    check(
      "# Budget\n\n- **Income** = 10k\n- [ ] Buy 2 apples\n```swift\n1 + 1\n```\nIncome / 2\n",
      [nil, nil, "10,000", nil, nil, nil, nil, "5,000", nil])
    check("\r\n42\r\n3 + 2\r\n", [nil, nil, "5", nil])
    check("", [nil])
  }

  func testFunctions() {
    check(
      "sqrt(16)\n2(3 + 4)\n10 mod 3\n5!\n50 as a % of 200\n3 GB in MB",
      ["4", "14", "1", "120", "25%", "3,000 MB"])
    check(
      "2026-12-21\n11/12/2026\n-2!\n(-1)!\n171!\n1 / 0",
      [nil, nil, "-2", nil, nil, nil])
  }

  func testSections() {
    check("Label: 12 + 3\n5\nsum\navg\nprev * 2", ["15", nil, "20", "10", "20"])
    check(
      "Coffee = 4\nCoffee + 2 =\nTotal = sum\n\n## Bus\nBus: 5\n\nGrand Total =",
      [nil, "6", "10", nil, nil, nil, nil, "15"])
    check("5% off 100\n5% on 100", ["95", "105"])
  }

  func testInvalidExpressions() {
    check(
      "1 / 0\n(1+2\n1 m + 2 kg\n1 to ft\n2 USD to XYZ\n10 USD + 1m\n1 +\n1e999 * 2",
      Array(repeating: nil, count: 8))
    check(String(repeating: "sqrt ", count: 200) + "1", [nil])
    check("1000 / 2 / 2", ["250"])
    check(String(repeating: "(", count: 5000) + "\n2 + 2", [nil, "4"])
  }
}
