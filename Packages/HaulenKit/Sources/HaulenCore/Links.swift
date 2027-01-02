import Foundation

public enum Links {
    public static let repository = URL(string: "https://github.com/dbarobin/haulen")!
    public static let issues = repository.appending(path: "issues")
    public static let license = repository.appending(path: "blob/main/LICENSE")
    public static let extensions = repository.appending(path: "tree/main/browser-extension")
    public static let sponsors = URL(string: "https://github.com/sponsors/dbarobin")!
    public static let donation = URL(string: "https://ko-fi.com/robinwen")!
    public static let latestRelease = URL(string: "https://api.github.com/repos/dbarobin/haulen/releases/latest")!
    public static let bundleID = "io.github.dbarobin.haulen"
}
