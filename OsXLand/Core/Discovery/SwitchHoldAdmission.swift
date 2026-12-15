import CoreGraphics

enum SwitchHoldAdmission {
    static func allows(heldOnlyBySwitch: Bool, switchSettled: Bool, mouseButtonDown: Bool,
                       finishingDrag: Bool, displayTransitionPending: Bool,
                       sessionInterrupted: Bool) -> Bool {
        heldOnlyBySwitch && switchSettled && !mouseButtonDown && !finishingDrag
            && !displayTransitionPending && !sessionInterrupted
    }

    static func missingTiledMembers(_ members: Set<CGWindowID>, listed: Set<CGWindowID>,
                                    held: Set<CGWindowID>) -> Set<CGWindowID> {
        members.subtracting(listed).subtracting(held)
    }
}
