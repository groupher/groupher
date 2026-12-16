'use client'

import { type ReactNode, useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react'

import { ANCHOR } from '~/const/dom'
import TYPE from '~/const/type'
import useDrawerOffset from '~/hooks/useDrawerOffset'
import usePageLock from '~/hooks/usePageLock'
import Portal from '~/ui/Portal'

import useSalon, { cn } from './salon'
import { CLOSE_ANIMATION_BUFFER_MS, CLOSE_ANIMATION_MS } from './salon/constant'

type TProps = {
  children: ReactNode
  show: boolean
  onClose: () => void
  type?: string
  wide?: boolean
  modal?: boolean
  suspended?: boolean
}

export default function Drawer({
  children,
  show,
  onClose,
  type = TYPE.DRAWER.POST_VIEW,
  wide,
  modal = false,
  suspended = false,
}: TProps) {
  const contentRef = useRef<HTMLDivElement | null>(null)
  const drawerRef = useRef<HTMLDivElement | null>(null)

  const [visible, setVisible] = useState(false)
  const [closing, setClosing] = useState(false)

  const closeTimerRef = useRef<number | null>(null)
  const enterFrameRef = useRef<number | null>(null)
  const didCloseRef = useRef(false)

  const { lockPageOnce, unlockPageOnce } = usePageLock()
  const { rightOffset, fromContentEdge } = useDrawerOffset()
  const s = useSalon({ visible, closing, type, rightOffset, fromContentEdge, wide })

  const clearCloseTimer = useCallback(() => {
    if (closeTimerRef.current) {
      window.clearTimeout(closeTimerRef.current)
      closeTimerRef.current = null
    }
  }, [])

  const clearEnterFrame = useCallback(() => {
    if (enterFrameRef.current) {
      window.cancelAnimationFrame(enterFrameRef.current)
      enterFrameRef.current = null
    }
  }, [])

  const commitClose = useCallback(() => {
    if (didCloseRef.current) return
    didCloseRef.current = true
    setVisible(false)
    setClosing(false)
    unlockPageOnce()
  }, [unlockPageOnce])

  const scheduleFallbackClose = useCallback(() => {
    clearCloseTimer()
    closeTimerRef.current = window.setTimeout(() => {
      closeTimerRef.current = null
      commitClose()
    }, CLOSE_ANIMATION_MS + CLOSE_ANIMATION_BUFFER_MS)
  }, [clearCloseTimer, commitClose])

  const triggerEnter = useCallback(() => {
    clearEnterFrame()
    didCloseRef.current = false
    setClosing(false)
    setVisible(false)

    void drawerRef.current?.offsetHeight

    enterFrameRef.current = window.requestAnimationFrame(() => {
      enterFrameRef.current = null
      setVisible(true)
    })

    return clearEnterFrame
  }, [clearEnterFrame])

  // show -> close orchestration (handles reopen while closing)
  useEffect(() => {
    if (show) {
      clearCloseTimer()
      lockPageOnce()
      if (closing) setClosing(false)

      return
    }

    // show=false -> start closing animation (but keep rendered until animation ends)
    if (visible && !closing) {
      setClosing(true)
      setVisible(false)
      scheduleFallbackClose()
      return
    }

    if (!visible && !closing) {
      unlockPageOnce()
    }
  }, [show, visible, closing, clearCloseTimer, scheduleFallbackClose, lockPageOnce, unlockPageOnce])

  // initial mount enter: when shown, run enter sequence once
  useLayoutEffect(() => {
    if (!show) return
    return triggerEnter()
  }, [show, triggerEnter])

  const handleDrawerTransitionEnd = useCallback(
    (e: React.TransitionEvent<HTMLDivElement>) => {
      if (e.target !== drawerRef.current) return
      if (closing && !visible && e.propertyName === 'opacity') {
        clearCloseTimer()
        commitClose()
      }
    },
    [closing, visible, clearCloseTimer, commitClose],
  )

  // unmount cleanup
  useEffect(() => {
    return () => {
      clearCloseTimer()
      clearEnterFrame()
      unlockPageOnce()
    }
  }, [clearCloseTimer, clearEnterFrame, unlockPageOnce])

  const isolateBackground = useCallback((layer: HTMLDivElement | null) => {
    const parent = layer?.parentElement
    if (!parent) return

    const isolated = new Set<HTMLElement>()
    const isolate = () => {
      for (const sibling of parent.children) {
        if (sibling instanceof HTMLElement && sibling !== layer && !sibling.inert) {
          sibling.inert = true
          isolated.add(sibling)
        }
      }
    }

    isolate()
    const observer = new MutationObserver(isolate)
    observer.observe(parent, { childList: true })

    return () => {
      observer.disconnect()
      for (const sibling of isolated) sibling.inert = false
    }
  }, [])

  if (!show && !visible && !closing) return null

  const content = (
    <>
      <div
        ref={drawerRef}
        className={s.drawer}
        style={s.drawerStyle}
        onTransitionEnd={handleDrawerTransitionEnd}
      >
        <div
          ref={contentRef}
          data-drawer-scroll-container='true'
          className={s.drawerContent}
          style={s.drawerContentStyle}
        >
          {children}
        </div>
      </div>

      <div
        role='presentation'
        aria-hidden='true'
        className={cn(s.overlay, ANCHOR.GLOBAL_BLUR_CLASS)}
        style={s.overlayStyle}
        // State drawer close is caller controlled
        onClick={onClose}
      />
    </>
  )

  return (
    <Portal>
      {modal ? (
        <div hidden={suspended} ref={suspended ? undefined : isolateBackground}>
          {content}
        </div>
      ) : (
        content
      )}
    </Portal>
  )
}
