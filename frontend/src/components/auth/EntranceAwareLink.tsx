import { forwardRef, type AnchorHTMLAttributes, type ReactNode } from 'react'
import { Link } from 'react-router-dom'

interface EntranceAwareLinkProps extends Omit<AnchorHTMLAttributes<HTMLAnchorElement>, 'href'> {
  to: string
  fullReload: boolean
  children: ReactNode
}

const EntranceAwareLink = forwardRef<HTMLAnchorElement, EntranceAwareLinkProps>(
  function EntranceAwareLink({ to, fullReload, children, ...props }, ref) {
    if (fullReload) {
      return (
        <a ref={ref} href={to} {...props}>
          {children}
        </a>
      )
    }

    return (
      <Link ref={ref} to={to} {...props}>
        {children}
      </Link>
    )
  },
)

export default EntranceAwareLink
