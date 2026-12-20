export default function useSalon() {
  return {
    wrapper: 'column w-full min-w-0 lg:pl-24 lg:pr-10',
    mobileNav: 'row-center flex-wrap gap-5 border-b border-divider pb-4 text-sm lg:hidden',
    nav: 'row-center flex-wrap gap-5 mt-6 text-sm text-digest',
    link: 'transition-colors hover:text-title',
    active: 'text-title font-medium',
    status: 'py-8 text-sm text-digest',
  }
}
