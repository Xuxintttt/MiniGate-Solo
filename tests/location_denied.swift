// Manual integration probe. Never linked into Solo. No coordinate is inspected.
// Run on a test machine only after the device-wide switch has been turned off.
// A timeout is inconclusive and must never be reported as a successful denial.
import Foundation
import CoreLocation
final class Denial: NSObject, CLLocationManagerDelegate {
  let manager = CLLocationManager()
  func start() {
    guard !CLLocationManager.locationServicesEnabled() else{print("Skipped: enabled");exit(2)}
    manager.delegate=self
    manager.requestLocation()
    DispatchQueue.main.asyncAfter(deadline:.now()+8){print("unconfirmed timeout");exit(3)}
    RunLoop.main.run()
  }
  func locationManager(_ manager: CLLocationManager,didUpdateLocations locations:[CLLocation]) {
    print("unexpected update");exit(4)
  }
  func locationManager(_ manager: CLLocationManager,didFailWithError error:Error) {
    let denied=(error as? CLError)?.code == .denied
    print("denied=",denied)
    exit(denied ? 0:1)
  }
}
let probe=Denial()
probe.start()
