import Foundation

struct BarHoverStateMachine {
    struct Target {
        let id: UInt32
        let screen: CGRect
        let bar: CGRect
        let opensUpward: Bool

        func reaches(_ pointer: CGPoint, revealed: Bool) -> Bool {
            let edge = opensUpward ? screen.minY : screen.maxY
            guard pointer.x >= screen.minX, pointer.x < screen.maxX,
                  pointer.y > screen.minY, pointer.y <= screen.maxY else { return false }
            if abs(pointer.y - edge) <= 3 { return true }
            guard revealed else { return false }
            // Keep the bar open across any offset between it and the screen edge.
            return opensUpward ? pointer.y <= bar.maxY : pointer.y >= bar.minY
        }
    }

    private(set) var managed: Set<UInt32> = []
    private(set) var revealed: Set<UInt32> = []

    mutating func sample(_ pointer: CGPoint, targets: [Target], held: Set<UInt32>) -> Bool {
        let managed = Set(targets.map(\.id))
        let revealed = Set(targets.filter { target in
            target.reaches(pointer, revealed: self.revealed.contains(target.id)) || held.contains(target.id)
        }.map(\.id))
        let changed = self.managed != managed || self.revealed != revealed
        self.managed = managed
        self.revealed = revealed
        return changed
    }

    func hides(_ id: UInt32) -> Bool { managed.contains(id) && !revealed.contains(id) }
}
