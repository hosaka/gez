import GameController

/// The gamepads iOS has connected, passed to gez as they are each frame
@MainActor final class Gamepads {
    private var ids: [ObjectIdentifier: Int32] = [:]
    private var lastId: Int32 = 0

    func pass() {
        var connected = Set<ObjectIdentifier>()
        for controller in GCController.controllers() {
            guard let pad = controller.extendedGamepad else { continue }
            let controllerId = ObjectIdentifier(controller)
            connected.insert(controllerId)
            let id = ids[controllerId] ?? {
                lastId &+= 1
                ids[controllerId] = lastId
                return lastId
            }()
            var axes: [Float] = [
                pad.leftThumbstick.xAxis.value, -pad.leftThumbstick.yAxis.value,
                pad.rightThumbstick.xAxis.value, -pad.rightThumbstick.yAxis.value,
                pad.leftTrigger.value, pad.rightTrigger.value,
                0, 0,
            ]
            gez_pad(id, controller.vendorName ?? "Gamepad", buttons(pad), &axes)
        }
        for (controllerId, id) in ids where !connected.contains(controllerId) {
            gez_pad_gone(id)
            ids[controllerId] = nil
        }
    }

    private func buttons(_ pad: GCExtendedGamepad) -> UInt32 {
        let held: [(PadButton, GCControllerButtonInput?)] = [
            (.leftFaceUp, pad.dpad.up),
            (.leftFaceRight, pad.dpad.right),
            (.leftFaceDown, pad.dpad.down),
            (.leftFaceLeft, pad.dpad.left),
            (.rightFaceUp, pad.buttonY),
            (.rightFaceRight, pad.buttonB),
            (.rightFaceDown, pad.buttonA),
            (.rightFaceLeft, pad.buttonX),
            (.leftTrigger1, pad.leftShoulder),
            (.leftTrigger2, pad.leftTrigger),
            (.rightTrigger1, pad.rightShoulder),
            (.rightTrigger2, pad.rightTrigger),
            (.middleLeft, pad.buttonOptions),
            (.middle, pad.buttonHome),
            (.middleRight, pad.buttonMenu),
            (.leftThumb, pad.leftThumbstickButton),
            (.rightThumb, pad.rightThumbstickButton),
        ]
        return held.reduce(0) { buttons, next in
            next.1?.isPressed == true ? buttons | 1 << next.0.rawValue : buttons
        }
    }
}

/// raylib's GamepadButton, which names them by where they are
private enum PadButton: UInt32 {
    case leftFaceUp = 1, leftFaceRight, leftFaceDown, leftFaceLeft
    case rightFaceUp, rightFaceRight, rightFaceDown, rightFaceLeft
    case leftTrigger1, leftTrigger2, rightTrigger1, rightTrigger2
    case middleLeft, middle, middleRight
    case leftThumb, rightThumb
}
