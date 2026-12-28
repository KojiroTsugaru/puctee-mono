//
//  Location.swift
//  puctee
//
//  Created by kj on 5/9/25.
//

import Foundation
import CoreLocation

struct Location: Codable, Equatable {
  let name: String
  let latitude: Double
  let longitude: Double
  
  var isUsable: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && CLLocationCoordinate2DIsValid(coordinate)
  }

  /// Only for comparing pins. Never send, draw or route to rounded values.
  var pinKey: String {
    // JavaScript toFixed rounds exact halves away from zero. A fused
    // comparison avoids turning a value just below half into a tie.
    func component(_ value: Double) -> Double {
      let scale = 1_000_000.0
      let lower = (abs(value) * scale).rounded(.down)
      let distanceToHalf = (-(lower + 0.5)).addingProduct(abs(value), scale)
      let rounded = (distanceToHalf < 0 ? lower : lower + 1) / scale
      return value < 0 ? -rounded : rounded
    }
    return String(format: "%.6f,%.6f", component(latitude), component(longitude))
  }

  var coordinate: CLLocationCoordinate2D {
    return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
  }
}

extension Location {
  init(from response: LocationResponse) {
    self.name = response.name
    self.latitude = response.latitude
    self.longitude = response.longitude
  }
}
