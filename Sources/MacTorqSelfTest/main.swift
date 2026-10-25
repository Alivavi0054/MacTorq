import Foundation

let allSuites: [TestSuite] = coreSuites + engineAndDriverSuites

let filters = Array(CommandLine.arguments.dropFirst())
exit(TestRunner.run(allSuites, filters: filters))
