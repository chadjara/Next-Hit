# App interface and usability

Apply these guidelines only to requested app UI work. For a review, describe the problem, its effect on the user, and the smallest useful fix. Leave the code unchanged unless implementation is requested. Leave unrelated screens alone. These guidelines do not apply to backend work, websites, or infrastructure.

Follow the project's design system and platform conventions, including Apple's Human Interface Guidelines for Apple apps. Preserve existing behavior and branding outside the requested changes. Protect user data, privacy, and accessibility. These guidelines grant no authority to introduce costs, change permissions, publish, or deploy.

## Design checks

Use judgment. Skip any principle that does not help the task.

1. **Jakob's law** — Use familiar navigation, gestures, labels, and standard controls. Keep common actions consistent across screens.
2. **Hick's law** — Make the next step obvious. Group secondary choices without burying frequent actions or adding needless taps.
3. **Fitts's law** — Keep frequent controls easy to reach and space targets to prevent mistakes. Aim for at least 44 × 44 pt hit areas on iOS.
4. **Von Restorff effect** — Give the most important action clear visual emphasis. Use labels or shape alongside color.
5. **Doherty threshold** — Acknowledge taps immediately, aiming for feedback within 100 ms on iOS. Keep slower work off the UI thread and show accurate status. Confirm success only after it happens.
6. **Miller's law** — Group related information and keep needed context visible. Split long forms only when it helps. Avoid arbitrary item limits.
7. **Goal-gradient effect** — Show real progress and remaining steps when a task has distinct stages. Preserve completed work when users go back.
8. **Aesthetic-usability effect** — Use consistent typography, spacing, contrast, and restrained motion. Keep text readable in supported themes and at larger sizes.
9. **Peak-end rule** — Make completion clear and give users a useful next step. Prevent mistakes, preserve input after errors, and offer recovery or undo where practical.

## Verification

For implemented changes, check the affected flow and nearby behavior. Test relevant loading, empty, error, and success states. Check supported screen sizes, appearance modes, and accessibility settings, including VoiceOver, Dynamic Type, and Reduce Motion on iOS. Run relevant existing tests and use a physical device when available for touch and performance checks. Report what was verified and any gaps. Keep unrelated redesign ideas separate.
