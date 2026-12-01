import Foundation

@main
struct LinuxJobChecks {
    static func main() throws {
        let stale = """
        {"id":"6f1c","project":"project","preset":"test","title":"Project · Test",
         "state":"succeeded","updatedAt":1790000000,"artifactStale":true,
         "artifactNote":"This run left the configured artifact untouched."}
        """
        let old = try JSONDecoder().decode(LinuxJob.self, from: Data(stale.utf8))
        precondition(old.artifactError == "This run left the configured artifact untouched.", "\(String(describing: old.artifactError))")

        let current = try JSONDecoder().decode(
            LinuxJob.self, from: Data(stale.replacingOccurrences(of: "artifactNote", with: "artifactError").utf8))
        precondition(current.artifactError == old.artifactError)

        let failed = """
        {"id":"6f1d","project":"project","preset":"test","title":"Project · Test",
         "state":"failed","updatedAt":1790000000,"error":"The Linux job worker stopped."}
        """
        let stopped = try JSONDecoder().decode(LinuxJob.self, from: Data(failed.utf8))
        precondition(stopped.artifactError == nil && stopped.error == "The Linux job worker stopped.")
        print("Job records decode the old artifact note, the current artifact error, and a job without either.")
    }
}
