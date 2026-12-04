////////////////////////////////////////////////////////////
//
// SFML - Simple and Fast Multimedia Library
// Copyright (C) 2007-2026 Marco Antognini (antognini.marco@gmail.com),
//                         Laurent Gomila (laurent@sfml-dev.org)
//
// This software is provided 'as-is', without any express or implied warranty.
// In no event will the authors be held liable for any damages arising from the use of this software.
//
// Permission is granted to anyone to use this software for any purpose,
// including commercial applications, and to alter it and redistribute it freely,
// subject to the following restrictions:
//
// 1. The origin of this software must not be misrepresented;
//    you must not claim that you wrote the original software.
//    If you use this software in a product, an acknowledgment
//    in the product documentation would be appreciated but is not required.
//
// 2. Altered source versions must be plainly marked as such,
//    and must not be misrepresented as being the original software.
//
// 3. This notice may not be removed or altered from any source distribution.
//
////////////////////////////////////////////////////////////

////////////////////////////////////////////////////////////
// Headers
////////////////////////////////////////////////////////////
#include <SFML/Window/CocoaInput.hpp>
#include <SFML/Window/InputImpl.hpp>
#include <SFML/Window/Window.hpp>
#include <SFML/Window/macOS/AutoreleasePoolWrapper.hpp>
#include <SFML/Window/macOS/HIDInputManager.hpp>
#import <SFML/Window/macOS/SFOpenGLView.h>

#include <SFML/System/Err.hpp>

#import <AppKit/AppKit.h>
#include <ostream>

////////////////////////////////////////////////////////////
/// In order to keep track of the keyboard's state and mouse buttons' state
/// we use the HID manager. Mouse position is handled differently.
///
////////////////////////////////////////////////////////////

namespace
{
SFOpenGLView* findOpenGLView(NSView* view)
{
    if ([view isKindOfClass:[SFOpenGLView class]])
        return static_cast<SFOpenGLView*>(view);

    for (NSView* subview in [view subviews]) // NOLINT(cppcoreguidelines-init-variables)
    {
        if (SFOpenGLView* const result = findOpenGLView(subview))
            return result;
    }
    return nil;
}

SFOpenGLView* getOpenGLView(sf::WindowHandle windowHandle)
{
    const id handle = static_cast<id>(windowHandle);
    NSView*  root   = nil;
    if ([handle isKindOfClass:[NSWindow class]])
        root = [static_cast<NSWindow*>(handle) contentView];
    else if ([handle isKindOfClass:[NSView class]])
        root = static_cast<NSView*>(handle);

    SFOpenGLView* const view = findOpenGLView(root);
    if (!view && handle)
        sf::err() << "Cannot find an SFML input view for the native window handle." << std::endl;
    return view;
}
} // namespace

namespace sf::macOS
{
NSTextInputContext* getTextInputContext(WindowHandle handle)
{
    return [getOpenGLView(handle) keyboardInputContext];
}
} // namespace sf::macOS

namespace sf::priv::InputImpl
{
////////////////////////////////////////////////////////////
bool isKeyPressed(Keyboard::Key key)
{
    const AutoreleasePool pool;
    return HIDInputManager::getInstance().isKeyPressed(key);
}


////////////////////////////////////////////////////////////
bool isKeyPressed(Keyboard::Scancode code)
{
    return HIDInputManager::getInstance().isKeyPressed(code);
}


////////////////////////////////////////////////////////////
Keyboard::Key localize(Keyboard::Scancode code)
{
    return HIDInputManager::getInstance().localize(code);
}


////////////////////////////////////////////////////////////
Keyboard::Scancode delocalize(Keyboard::Key key)
{
    return HIDInputManager::getInstance().delocalize(key);
}


////////////////////////////////////////////////////////////
String getDescription(Keyboard::Scancode code)
{
    return HIDInputManager::getInstance().getDescription(code);
}


////////////////////////////////////////////////////////////
void setVirtualKeyboardVisible(bool /*visible*/)
{
    // Not applicable
}


////////////////////////////////////////////////////////////
bool isMouseButtonPressed(Mouse::Button button)
{
    const AutoreleasePool pool;
    const NSUInteger      state = [NSEvent pressedMouseButtons];
    const NSUInteger      flag  = 1 << static_cast<int>(button);
    return (state & flag) != 0;
}


////////////////////////////////////////////////////////////
Vector2i getMousePosition()
{
    const AutoreleasePool pool;
    // The global desktop origin and scale belong to the primary screen, independent of the key window.
    NSScreen* const primary = [[NSScreen screens] firstObject];
    const NSPoint   pos     = [NSEvent mouseLocation];
    const CGFloat   scale   = [primary backingScaleFactor];
    return Vector2i(Vector2(pos.x, NSMaxY([primary frame]) - pos.y) * scale);
}


////////////////////////////////////////////////////////////
Vector2i getMousePosition(const sf::WindowBase& relativeTo)
{
    const AutoreleasePool pool;
    SFOpenGLView* const   view = getOpenGLView(relativeTo.getNativeHandle());

    // No view ?
    if (view == nil)
        return {};

    // Use -cursorPositionFromEvent: with nil.
    const NSPoint pos = [view cursorPositionFromEvent:nil];

    return Vector2i(Vector2(pos.x, pos.y) * [view displayScaleFactor]);
}


////////////////////////////////////////////////////////////
void setMousePosition(Vector2i position)
{
    const AutoreleasePool pool;
    // Here we don't need to reverse the coordinates.
    const CGFloat scale = [[[NSScreen screens] firstObject] backingScaleFactor];
    const CGPoint pos   = CGPointMake(position.x / scale, position.y / scale);

    // Place the cursor.
    CGWarpMouseCursorPosition(pos);
}


////////////////////////////////////////////////////////////
void setMousePosition(Vector2i position, const WindowBase& relativeTo)
{
    const AutoreleasePool pool;
    SFOpenGLView* const   view = getOpenGLView(relativeTo.getNativeHandle());

    // No view ?
    if (view == nil)
        return;

    // Let SFOpenGLView compute the position in global coordinate
    const CGFloat scale = [view displayScaleFactor];
    const NSPoint point = NSMakePoint(position.x / scale, position.y / scale);
    CGWarpMouseCursorPosition([view computeGlobalPositionOfRelativePoint:point]);
}


////////////////////////////////////////////////////////////
bool isTouchDown(unsigned int /*finger*/)
{
    // Not applicable
    return false;
}


////////////////////////////////////////////////////////////
Vector2i getTouchPosition(unsigned int /*finger*/)
{
    // Not applicable
    return {};
}


////////////////////////////////////////////////////////////
Vector2i getTouchPosition(unsigned int /*finger*/, const WindowBase& /*relativeTo*/)
{
    // Not applicable
    return {};
}

} // namespace sf::priv::InputImpl
