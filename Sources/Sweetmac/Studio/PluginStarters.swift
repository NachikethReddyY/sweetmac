/// Ready-made plugins, short enough to read before turning on.
struct PluginStarter: Identifiable {
  let id: String
  let manifest: PluginManifest
  let code: String

  private static func make(_ id: String, _ name: String, _ summary: String, _ symbol: String, _ every: Double, _ code: String)
    -> PluginStarter
  {
    PluginStarter(
      id: id, manifest: PluginManifest(name: name, summary: summary, symbol: symbol, script: "main.sh", every: every),
      code: code)
  }

  static let all: [PluginStarter] = [
    make(
      "disk-space", "Disk Space", "How much room is left on this Mac.", "internaldrive", 60,
      #"""
      df -H /System/Volumes/Data | awk 'NR==2 {
        printf "{\"title\":\"%s free\",\"subtitle\":\"of %s\",\"rows\":[{\"label\":\"Used\",\"value\":\"%s\"}]}", $4, $2, $5
      }'
      """#),
    make(
      "busy-apps", "Busy Apps", "What is using the processor right now.", "flame", 5,
      #"""
      echo "Busiest now"
      ps -Aceo pcpu=,comm= -r | head -4 | awk '{ cpu=$1; $1=""; printf "%s%%  %s\n", cpu, substr($0, 2) }'
      """#),
    make(
      "world-clock", "World Clock", "The time where your people are.", "globe", 30,
      #"""
      # Edit the cities: a label and a time zone name.
      echo "World Clock"
      for place in "London Europe/London" "New York America/New_York" "Tokyo Asia/Tokyo"; do
        zone=${place##* }
        echo "${place% *}  $(TZ=$zone date '+%H:%M')"
      done
      """#),
  ]
}
