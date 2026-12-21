import Foundation
import WorkingHoursKit

umask(0o077)
exit(CommandLineTool.main(Array(CommandLine.arguments.dropFirst())))
