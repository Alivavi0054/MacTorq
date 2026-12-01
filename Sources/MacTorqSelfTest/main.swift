import Foundation

let allSuites: [TestSuite] = coreSuites + engineAndDriverSuites + runtimeAndLibrarySuites + steamSuites + coachSuites

let filters = Array(CommandLine.arguments.dropFirst())
exit(TestRunner.run(allSuites, filters: filters))
