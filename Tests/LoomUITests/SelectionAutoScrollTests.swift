import Testing
import LoomUI

// A selection dragged past the edge of the chat or of the terminal: the
// farther past, the faster the view scrolls.

@Suite("SelectionAutoScroll — the speed past the edge")
struct SelectionAutoScrollTests {

    @Test("inside the viewport, nothing scrolls")
    func inside() {
        #expect(SelectionAutoScrollSpeed.step(distance: 0) == 0)
        #expect(SelectionAutoScrollSpeed.step(distance: -40) == 0)
    }

    @Test("the speed grows with the distance, then stops growing")
    func grows() {
        let near = SelectionAutoScrollSpeed.step(distance: 4)
        let far = SelectionAutoScrollSpeed.step(distance: 120)
        #expect(near > 0)
        #expect(far > near)
        #expect(SelectionAutoScrollSpeed.step(distance: 400)
                == SelectionAutoScrollSpeed.step(distance: SelectionAutoScrollSpeed.reach))
    }
}
